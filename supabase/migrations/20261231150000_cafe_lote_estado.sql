-- Estado y peso actual de cada lote, materializados (Fase 4 del traspaso de Cofradía a producción).
--
-- Problema: `cafe.v_lotes` calculaba `estado` y `peso_actual_kg` para TODOS los lotes del cliente en cada consulta
-- (subconsultas sobre `v_lote_etapas`, `v_lote_pesos` → `v_origenes_disponibles` y `procesos`), y con RLS cada una de
-- esas lecturas paga las políticas. Filtrar por estado obligaba a calcularlo todo antes de poder filtrar: con 600 lotes,
-- 2,6 s por página (statement timeout 57014 en blue-pre con solo 92 lotes).
--
-- Solución: `cafe.lote_estado` (una fila por lote) con lo caro de calcular ya resuelto (estado, peso actual, servicios
-- requeridos y completados, valor de servicios, desvío), e índice (tenant_id, estado). Si solo se materializara el
-- estado, la página filtrada seguiría calculando los avances de TODOS los lotes del filtro antes de ordenar y limitar. Se mantiene con triggers sobre las ÚNICAS tablas de las que depende el cálculo
-- (`cafe.lotes`, `cafe.procesos`, `cafe.remisiones_lotes`), así que cubre todas las rutas que cambian el estado
-- (registrar/anular proceso, empaque, reapertura, remisiones, edición y anulación del lote) sin tocar ninguna RPC.
-- `v_lotes` lee la tabla; su contrato (columnas, tipos, valores) no cambia.
--
-- Por qué una tabla lateral y no columnas de `cafe.lotes`: `lotes_proteger` rechaza cualquier UPDATE de un lote anulado,
-- `set_updated` cambiaría `updated_at/by` del lote en cada recálculo, `audit_lotes` registraría cada refresco como un
-- cambio del lote y `lotes_edicion_directa` vigila los UPDATE directos. Una tabla derivada no choca con ninguno.
--
-- Excepciones documentadas a las reglas del repo:
--   · SECURITY DEFINER en `refrescar_estado_lote` y en la función de los triggers: la app no tiene INSERT/UPDATE sobre
--     `lote_estado` (es un dato derivado) y el trigger corre con los permisos del usuario que cambió el proceso, que
--     puede ser un operativo. Solo toca la fila del lote que recibe por parámetro y `search_path = ''`.
--   · Sin `audit.activar`: es una caché recalculable; auditarla duplicaría cada cambio de procesos y remisiones.
--
-- Compatible hacia atrás: tabla nueva + `CREATE OR REPLACE VIEW` con las mismas columnas y tipos.

create table cafe.lote_estado (
  lote_id              uuid primary key,
  tenant_id            uuid not null default public.tenant_actual() references public.tenants,
  estado               text not null
                       check (estado in ('anulado', 'entregado', 'recibido', 'listo', 'parcial', 'en_proceso')),
  -- Sin redondear: la vista aplica el mismo round(…, 3) de siempre, de modo que merma_total_pct no cambia.
  -- El estado que tendría el lote si no hubiera remisión activa. `v_lotes` lo muestra en lugar de «entregado» a quien no
  -- tiene el módulo `cafe.remisiones` (antes lo daba el RLS de remisiones_lotes al calcularlo en vivo).
  estado_sin_entrega   text not null
                       check (estado_sin_entrega in ('anulado', 'recibido', 'listo', 'parcial', 'en_proceso')),
  peso_actual_kg       numeric not null,
  peso_actual_estimado boolean not null,
  servicios_requeridos cafe.tipo_proceso[] not null,
  servicios_completados bigint not null,
  valor_servicios      numeric not null,
  tiene_desvio         boolean not null,
  created_at           timestamptz not null default now(),
  created_by           uuid default auth.uid() references auth.users,
  updated_at           timestamptz,
  updated_by           uuid references auth.users,
  constraint lote_estado_lote_fk foreign key (tenant_id, lote_id)
    references cafe.lotes (tenant_id, id) on delete cascade
);

create index lote_estado_tenant_estado_idx on cafe.lote_estado (tenant_id, estado);

create trigger set_updated before update on cafe.lote_estado
  for each row execute function public.set_updated();

alter table cafe.lote_estado enable row level security;

-- Mismo criterio de lectura que `cafe.lotes`.
create policy lote_estado_select on cafe.lote_estado for select to authenticated
  using (tenant_id = (select public.tenant_actual())
         and (select public.tenant_tiene_modulo('cafe.recepcion')));

-- La app solo lee; escriben los triggers (SECURITY DEFINER) y el service_role (operaciones y reparaciones).
revoke all on table cafe.lote_estado from public, anon, authenticated, service_role;
grant select on table cafe.lote_estado to authenticated;
grant select, insert, update, delete on table cafe.lote_estado to service_role;

-- Cálculo (única fuente) ------------------------------------------------------------------------------------
-- Es exactamente lo que antes hacía `v_lotes` en línea. SECURITY INVOKER: quien lo llama decide con qué permisos
-- lee las vistas de etapas y pesos (el refresco lo llama como definer; los tests, como dueño).
create or replace function cafe._calcular_estado_lote(p_lote uuid)
returns table (
  estado text, estado_sin_entrega text, peso_actual_kg numeric, peso_actual_estimado boolean,
  servicios_requeridos cafe.tipo_proceso[], servicios_completados bigint, valor_servicios numeric, tiene_desvio boolean
)
language sql
stable
set search_path = ''
as $$
  select
    case
      when l.anulado_at is not null then 'anulado'
      when exists (select 1 from cafe.remisiones_lotes rl where rl.lote_id = l.id and rl.activa) then 'entregado'
      when coalesce(et.n_etapas, 0) = 0 then 'recibido'
      when coalesce(et.completados, 0) = cardinality(req.servicios_requeridos) then 'listo'
      when coalesce(et.n_parciales, 0) > 0 then 'parcial'
      else 'en_proceso'
    end,
    case
      when l.anulado_at is not null then 'anulado'
      when coalesce(et.n_etapas, 0) = 0 then 'recibido'
      when coalesce(et.completados, 0) = cardinality(req.servicios_requeridos) then 'listo'
      when coalesce(et.n_parciales, 0) > 0 then 'parcial'
      else 'en_proceso'
    end,
    pa.peso_actual_kg,
    pa.estimado,
    req.servicios_requeridos,
    coalesce(et.completados, 0::bigint),
    coalesce(et.valor_servicios, 0::numeric),
    coalesce(et.desvios, 0::bigint) > 0
    from cafe.lotes l
    cross join lateral (select cafe.servicios_requeridos(l.*) as servicios_requeridos) req
    left join lateral (
      select count(*) as n_etapas,
             count(*) filter (where e.parcial) as n_parciales,
             count(*) filter (where e.completo and e.tipo = any (req.servicios_requeridos)) as completados,
             sum(e.valor) as valor_servicios,
             sum(e.desvios) as desvios
        from cafe.v_lote_etapas e
       where e.lote_id = l.id
    ) et on true
    cross join lateral (
      select coalesce(max(lp.peso_actual_kg), 0::numeric) as peso_actual_kg,
             coalesce(bool_or(lp.estimado), false) as estimado
        from cafe.v_lote_pesos lp
       where lp.lote_id = l.id
    ) pa
   where l.id = p_lote
$$;

revoke all on function cafe._calcular_estado_lote(uuid) from public, anon;
grant execute on function cafe._calcular_estado_lote(uuid) to authenticated, service_role;

-- Refresco de un lote: solo escribe si algo cambió (sin ruido de updated_at ni de escrituras inútiles).
create or replace function cafe.refrescar_estado_lote(p_lote uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v        record;
begin
  select l.tenant_id into v_tenant from cafe.lotes l where l.id = p_lote;
  if not found then
    return;  -- el lote ya no existe (su fila de estado cae en cascada con él)
  end if;

  select * into v from cafe._calcular_estado_lote(p_lote);

  insert into cafe.lote_estado as le (tenant_id, lote_id, estado, estado_sin_entrega, peso_actual_kg, peso_actual_estimado,
                                      servicios_requeridos, servicios_completados, valor_servicios, tiene_desvio)
  values (v_tenant, p_lote, v.estado, v.estado_sin_entrega, v.peso_actual_kg, v.peso_actual_estimado,
          v.servicios_requeridos, v.servicios_completados, v.valor_servicios, v.tiene_desvio)
  on conflict (lote_id) do update
     set estado                = excluded.estado,
         estado_sin_entrega    = excluded.estado_sin_entrega,
         peso_actual_kg        = excluded.peso_actual_kg,
         peso_actual_estimado  = excluded.peso_actual_estimado,
         servicios_requeridos  = excluded.servicios_requeridos,
         servicios_completados = excluded.servicios_completados,
         valor_servicios       = excluded.valor_servicios,
         tiene_desvio          = excluded.tiene_desvio
   where (le.estado, le.estado_sin_entrega, le.peso_actual_kg, le.peso_actual_estimado, le.servicios_requeridos,
          le.servicios_completados, le.valor_servicios, le.tiene_desvio)
         is distinct from (excluded.estado, excluded.estado_sin_entrega, excluded.peso_actual_kg, excluded.peso_actual_estimado,
                           excluded.servicios_requeridos, excluded.servicios_completados,
                           excluded.valor_servicios, excluded.tiene_desvio);
end $$;

revoke all on function cafe.refrescar_estado_lote(uuid) from public, anon, authenticated;
grant execute on function cafe.refrescar_estado_lote(uuid) to service_role;

-- Triggers ----------------------------------------------------------------------------------------------------
create or replace function cafe._trg_refrescar_estado_lote()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_table_name = 'lotes' then
    perform cafe.refrescar_estado_lote(new.id);
    return null;
  end if;

  -- procesos y remisiones_lotes: el lote al que apuntan (y el anterior, si una fila cambió de lote).
  if tg_op <> 'DELETE' then
    perform cafe.refrescar_estado_lote(new.lote_id);
  end if;
  if tg_op = 'DELETE' or (tg_op = 'UPDATE' and old.lote_id is distinct from new.lote_id) then
    perform cafe.refrescar_estado_lote(old.lote_id);
  end if;
  return null;
end $$;

revoke all on function cafe._trg_refrescar_estado_lote() from public, anon, authenticated;

-- Prefijo «zz_»: los AFTER se disparan por orden alfabético y este debe ir el último, tras las demás
-- comprobaciones (saldos, baches) de la misma fila.
create trigger zz_lote_estado after insert or update or delete on cafe.procesos
  for each row execute function cafe._trg_refrescar_estado_lote();

create trigger zz_lote_estado after insert or update of activa, lote_id or delete on cafe.remisiones_lotes
  for each row execute function cafe._trg_refrescar_estado_lote();

-- Del lote dependen: la línea y los servicios (qué pasos exige), el peso recibido (base de saldos) y la anulación.
create trigger zz_lote_estado after insert or update of linea, servicios, peso_recibido_kg, anulado_at on cafe.lotes
  for each row execute function cafe._trg_refrescar_estado_lote();

-- Backfill ----------------------------------------------------------------------------------------------------
insert into cafe.lote_estado (tenant_id, lote_id, estado, estado_sin_entrega, peso_actual_kg, peso_actual_estimado,
                              servicios_requeridos, servicios_completados, valor_servicios, tiene_desvio)
select l.tenant_id, l.id, c.estado, c.estado_sin_entrega, c.peso_actual_kg, c.peso_actual_estimado,
       c.servicios_requeridos, c.servicios_completados, c.valor_servicios, c.tiene_desvio
  from cafe.lotes l
  cross join lateral cafe._calcular_estado_lote(l.id) c;

-- v_lotes ------------------------------------------------------------------------------------------------------
-- Mismas columnas, tipos y orden que antes. Todo lo calculado sale de `lote_estado` (LEFT JOIN: un lote nunca
-- desaparece del listado; los tests garantizan que todos tienen su fila). Con un filtro de estado el planificador
-- convierte el LEFT en inner y arranca por el índice (tenant_id, estado).
create or replace view cafe.v_lotes with (security_invoker = true) as
select
  l.id,
  l.tenant_id,
  l.codigo,
  l.linea,
  l.tercero_id,
  t.nombre as tercero_nombre,
  t.identificacion as tercero_identificacion,
  l.tipo_cafe_id,
  tc.nombre as tipo_cafe_nombre,
  l.fecha_recepcion,
  l.peso_recibido_kg,
  null::smallint as num_bultos,
  l.humedad_pct,
  l.densidad,
  l.alertas_calidad,
  l.rangos_calidad,
  l.servicios,
  l.nivel_tueste,
  l.precio_compra_kg,
  l.valor_compra,
  l.factura_proveedor,
  l.observaciones,
  l.anulado_at,
  l.anulado_por,
  l.motivo_anulacion,
  l.created_at,
  l.created_by,
  le.servicios_requeridos,
  le.servicios_completados,
  (le.servicios_completados::text || ' de '::text) || cardinality(le.servicios_requeridos)::text as avance_texto,
  -- «entregado» solo si quien consulta VE la remisión activa, exactamente como cuando se calculaba en vivo: sin el módulo
  -- `cafe.remisiones` el RLS de remisiones_lotes la oculta y el lote se ve con el estado que tendría sin entrega. Mirar la
  -- visibilidad (y no el módulo) da lo mismo para cualquier rol, incluidos los que se saltan el RLS.
  case
    when le.estado = 'entregado'
         and not exists (select 1 from cafe.remisiones_lotes rl where rl.lote_id = l.id and rl.activa)
      then le.estado_sin_entrega
    else le.estado
  end as estado,
  round(le.peso_actual_kg, 3)::numeric(12,3) as peso_actual_kg,
  case
    when le.peso_actual_estimado then null::numeric
    else l.peso_recibido_kg - round(le.peso_actual_kg, 3)
  end::numeric(12,3) as merma_total_kg,
  case
    when le.peso_actual_estimado then null::numeric
    else round((l.peso_recibido_kg - le.peso_actual_kg) / l.peso_recibido_kg * 100::numeric, 3)
  end::numeric(7,3) as merma_total_pct,
  le.valor_servicios::numeric(14,2) as valor_servicios,
  le.tiene_desvio,
  l.perfil_temp_c,
  l.perfil_tiempo_min,
  le.peso_actual_estimado
from cafe.lotes l
  left join public.terceros t on t.id = l.tercero_id
  left join cafe.tipos_cafe tc on tc.id = l.tipo_cafe_id
  left join cafe.lote_estado le on le.lote_id = l.id;
