-- Estado y peso actual de los lotes materializados (cafe.lote_estado), mantenidos por triggers sobre cafe.procesos,
-- cafe.remisiones_lotes y cafe.lotes, y leídos por cafe.v_lotes. Cubre: estructura y privilegios, que todo lote tiene su
-- fila, que cada ruta que cambia el estado lo refresca (compra/recepción, proceso parcial y completo, entrega, anulación
-- de remisión, anulación de proceso, anulación del lote), que lo guardado coincide con el cálculo en vivo y el
-- aislamiento entre clientes. Todo se crea AQUÍ dentro de la transacción (rollback al final).
--   u1 owner A   u2 admin A   u3 operativo A   u4 viewer A   u5 owner B
begin;

select plan(31);

insert into auth.users (id, aud, role, email) values
  ('00000000-0000-0000-0000-0000000099e1', 'authenticated', 'authenticated', 'owner-a@estado.test'),
  ('00000000-0000-0000-0000-0000000099e2', 'authenticated', 'authenticated', 'admin-a@estado.test'),
  ('00000000-0000-0000-0000-0000000099e3', 'authenticated', 'authenticated', 'operativo-a@estado.test'),
  ('00000000-0000-0000-0000-0000000099e4', 'authenticated', 'authenticated', 'viewer-a@estado.test'),
  ('00000000-0000-0000-0000-0000000099e5', 'authenticated', 'authenticated', 'owner-b@estado.test');

select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
select set_config('request.jwt.claim.role', 'service_role', true);
select platform.crear_tenant('Estado A', 'estado-a-t', 'cafe');
select platform.crear_tenant('Estado B', 'estado-b-t', 'cafe');
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.role', '', true);

create temp table ids as
select 'a' as clave, id from public.tenants where slug = 'estado-a-t'
union all select 'b', id from public.tenants where slug = 'estado-b-t';
grant select on ids to authenticated;

insert into public.tenant_members (user_id, tenant_id, rol)
select m.user_id::uuid, (select id from ids where clave = m.t), m.rol::public.rol_tenant
  from (values
    ('00000000-0000-0000-0000-0000000099e1', 'a', 'owner'),
    ('00000000-0000-0000-0000-0000000099e2', 'a', 'admin'),
    ('00000000-0000-0000-0000-0000000099e3', 'a', 'operativo'),
    ('00000000-0000-0000-0000-0000000099e4', 'a', 'viewer'),
    ('00000000-0000-0000-0000-0000000099e5', 'b', 'owner')) as m(user_id, t, rol);

with t as (
  insert into public.terceros (tenant_id, nombre, direccion, telefono, identificacion, roles)
  select i.id, x.nombre, 'Calle 1', '3000000000', x.identificacion, x.roles
    from (values ('a', 'Proveedor A', '9900001', array['proveedor']),
                 ('a', 'Cliente A',   '9900002', array['cliente_servicio']),
                 ('b', 'Proveedor B', '9900003', array['proveedor'])) as x(t, nombre, identificacion, roles)
    join ids i on i.clave = x.t
  returning identificacion, id
)
insert into ids select case identificacion when '9900001' then 'pa' when '9900002' then 'ca' else 'pb' end, id from t;
insert into ids select 'xa', t.id from cafe.tipos_cafe t join ids i on i.id = t.tenant_id and i.clave = 'a' where t.nombre = 'Excelso';
insert into ids select 'xb', t.id from cafe.tipos_cafe t join ids i on i.id = t.tenant_id and i.clave = 'b' where t.nombre = 'Excelso';

create temp table res (k text primary key, r jsonb);
grant select, insert on res to authenticated;

create or replace function pg_temp.hoy() returns text language sql as $$ select to_char(current_date, 'YYYY-MM-DD') $$;
grant execute on function pg_temp.hoy() to authenticated;
create or replace function pg_temp.lid(p_k text) returns uuid language sql as $$ select (r ->> 'id')::uuid from res where k = p_k $$;
grant execute on function pg_temp.lid(text) to authenticated;
create or replace function pg_temp.rid(p_k text) returns uuid language sql as $$ select coalesce((r ->> 'id')::uuid, (r ->> 'proceso_id')::uuid) from res where k = p_k $$;
grant execute on function pg_temp.rid(text) to authenticated;

-- Estado guardado y estado en vivo de un lote, con la misma forma para compararlos.
create or replace function pg_temp.estado(p_k text) returns text language sql as $$
  select estado from cafe.lote_estado where lote_id = pg_temp.lid(p_k) $$;
grant execute on function pg_temp.estado(text) to authenticated;

create or replace function pg_temp.comprar(p_k text, p_peso numeric) returns void language plpgsql as $$
begin
  insert into res select p_k, cafe.registrar_compra(jsonb_build_object(
    'tercero_id', (select id from ids where clave = 'pa'), 'tipo_cafe_id', (select id from ids where clave = 'xa'),
    'fecha', pg_temp.hoy(), 'peso_kg', p_peso, 'precio_kg', 20000));
end $$;
grant execute on function pg_temp.comprar(text, numeric) to authenticated;

create or replace function pg_temp.comprar_b() returns void language plpgsql as $$
begin
  insert into res select 'MPB', cafe.registrar_compra(jsonb_build_object(
    'tercero_id', (select id from ids where clave = 'pb'), 'tipo_cafe_id', (select id from ids where clave = 'xb'),
    'fecha', pg_temp.hoy(), 'peso_kg', 50, 'precio_kg', 20000));
end $$;
grant execute on function pg_temp.comprar_b() to authenticated;

create or replace function pg_temp.recibir(p_k text, p_peso numeric, p_servicios text[]) returns void language plpgsql as $$
begin
  insert into res select p_k, cafe.registrar_recepcion(jsonb_build_object(
    'tercero_id', (select id from ids where clave = 'ca'), 'fecha', pg_temp.hoy(), 'peso_kg', p_peso,
    'servicios', to_jsonb(p_servicios),
    'nivel_tueste', case when 'tostion' = any (p_servicios) then 'medio' end));
end $$;
grant execute on function pg_temp.recibir(text, numeric, text[]) to authenticated;

create or replace function pg_temp.baches(p_kg numeric) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('peso_entrada_kg', e.v::numeric, 'temperatura_c', 216, 'tiempo_min', 17) order by e.n)
    from jsonb_array_elements_text(cafe.sugerir_baches(p_kg) -> 'baches') with ordinality as e(v, n)
$$;
grant execute on function pg_temp.baches(numeric) to authenticated;

create or replace function pg_temp.reg(p_res text, p_lote text, p_tipo text, p_extra jsonb default '{}') returns void language plpgsql as $$
begin
  insert into res select p_res, cafe.registrar_proceso(
    jsonb_build_object('lote_id', pg_temp.lid(p_lote), 'tipo', p_tipo, 'fecha', pg_temp.hoy()) || p_extra);
end $$;
grant execute on function pg_temp.reg(text, text, text, jsonb) to authenticated;

-- 1. Estructura y privilegios ------------------------------------------------------------------------------------
select has_table('cafe', 'lote_estado', 'existe cafe.lote_estado');
select ok((select relrowsecurity from pg_class where oid = 'cafe.lote_estado'::regclass), 'tiene RLS activada');
select ok(
  has_table_privilege('authenticated', 'cafe.lote_estado', 'select')
  and not has_table_privilege('authenticated', 'cafe.lote_estado', 'insert')
  and not has_table_privilege('authenticated', 'cafe.lote_estado', 'update')
  and not has_table_privilege('authenticated', 'cafe.lote_estado', 'delete')
  and not has_table_privilege('anon', 'cafe.lote_estado', 'select'),
  'la app solo lee: sin INSERT/UPDATE/DELETE para authenticated y sin acceso para anon'
);
select ok(
  not has_function_privilege('authenticated', 'cafe.refrescar_estado_lote(uuid)', 'execute')
  and not has_function_privilege('anon', 'cafe.refrescar_estado_lote(uuid)', 'execute')
  and has_function_privilege('service_role', 'cafe.refrescar_estado_lote(uuid)', 'execute'),
  'refrescar_estado_lote solo lo ejecuta el service_role'
);
select has_index('cafe', 'lote_estado', 'lote_estado_tenant_estado_idx', 'tiene el índice (tenant_id, estado)');
select is(
  (select count(*)::int from pg_trigger t
    where t.tgname = 'zz_lote_estado' and not t.tgisinternal
      and t.tgrelid in ('cafe.procesos'::regclass, 'cafe.remisiones_lotes'::regclass, 'cafe.lotes'::regclass)),
  3, 'hay un trigger de refresco en procesos, remisiones_lotes y lotes'
);
select ok(
  (select bool_and(coalesce(c.reloptions, '{}') @> array['security_invoker=true']) from pg_class c where c.oid = 'cafe.v_lotes'::regclass),
  'v_lotes sigue siendo security_invoker'
);

-- 2. Cada ruta que cambia el estado lo refresca (operativo de A) --------------------------------------------
select tests.autenticar_como('operativo-a@estado.test');

select pg_temp.comprar('MP1', 320);
select is(pg_temp.estado('MP1'), 'recibido', 'una compra nace «recibido»');
select is((select peso_actual_kg from cafe.lote_estado where lote_id = pg_temp.lid('MP1')), 320.000, 'con el peso recibido como peso actual');
select is((select servicios_requeridos::text from cafe.lote_estado where lote_id = pg_temp.lid('MP1')), '{tostion,empaque}', 'y los servicios que exige la marca propia');

select pg_temp.reg('T1', 'MP1', 'tostion', jsonb_build_object('nivel_tueste', 'medio', 'peso_entrada_kg', 118, 'baches', pg_temp.baches(118)));
select is(pg_temp.estado('MP1'), 'parcial', 'una tostión de 118 de 320 kg deja el lote «parcial»');

select pg_temp.reg('T2', 'MP1', 'tostion', jsonb_build_object('nivel_tueste', 'medio', 'peso_entrada_kg', 202, 'baches', pg_temp.baches(202)));
select is(pg_temp.estado('MP1'), 'en_proceso', 'toda la tostión hecha y sin empaque: «en_proceso»');
select is(
  (select servicios_completados from cafe.lote_estado where lote_id = pg_temp.lid('MP1')), 1::bigint,
  'y cuenta 1 servicio completado'
);

-- Un servicio de trilla de principio a fin: recibido → listo → entregado → (anula remisión) listo → (anula proceso) recibido.
select pg_temp.recibir('S1', 100, array['trilla']);
select is(pg_temp.estado('S1'), 'recibido', 'una recepción de servicio nace «recibido»');

select pg_temp.reg('TR1', 'S1', 'trilla', jsonb_build_object('peso_entrada_kg', 100, 'peso_salida_kg', 80));
select is(pg_temp.estado('S1'), 'listo', 'con la trilla completa, el lote está «listo»');
select is((select round(peso_actual_kg, 3) from cafe.lote_estado where lote_id = pg_temp.lid('S1')), 80.000, 'y su peso actual es la salida de la trilla');

insert into res select 'R1', cafe.entregar_lotes(jsonb_build_object('lote_ids', jsonb_build_array(pg_temp.lid('S1')),
  'fecha', pg_temp.hoy(), 'recibe_nombre', 'Ana Ruiz', 'recibe_documento', '1020304050'));
select is(pg_temp.estado('S1'), 'entregado', 'entregarlo lo deja «entregado»');

reset role;
select tests.autenticar_como('admin-a@estado.test');
select cafe.anular_remision((select (r ->> 'id')::uuid from res where k = 'R1'), 'Se entregó al cliente equivocado');
select is(pg_temp.estado('S1'), 'listo', 'anular la remisión devuelve el lote a «listo»');

select cafe.anular_proceso(pg_temp.rid('TR1'), 'Error de pesaje');
select is(pg_temp.estado('S1'), 'recibido', 'anular el único proceso lo devuelve a «recibido»');
select is((select round(peso_actual_kg, 3) from cafe.lote_estado where lote_id = pg_temp.lid('S1')), 100.000, 'con su peso recibido otra vez');

-- Anulación del lote (sin procesos). Se escribe como dueño de la base: el trigger no depende de quién cambie la fila.
select pg_temp.recibir('S2', 40, array['trilla']);
reset role;
update cafe.lotes set anulado_at = now(), motivo_anulacion = 'Duplicado' where id = pg_temp.lid('S2');
select is(pg_temp.estado('S2'), 'anulado', 'anular el lote lo marca «anulado» (aunque lotes_proteger bloquee ya sus UPDATE)');

-- 3. Coherencia con el cálculo en vivo y con v_lotes ---------------------------------------------------------
reset role;
select is(
  (select count(*)::int from cafe.lotes l where not exists (select 1 from cafe.lote_estado e where e.lote_id = l.id)),
  0, 'todo lote tiene su fila de estado'
);
select is(
  (select count(*)::int
     from cafe.lote_estado e
     cross join lateral cafe._calcular_estado_lote(e.lote_id) c
    where (e.estado, e.estado_sin_entrega, e.peso_actual_kg, e.peso_actual_estimado, e.servicios_requeridos, e.servicios_completados,
           e.valor_servicios, e.tiene_desvio)
          is distinct from (c.estado, c.estado_sin_entrega, c.peso_actual_kg, c.peso_actual_estimado, c.servicios_requeridos,
                            c.servicios_completados, c.valor_servicios, c.tiene_desvio)),
  0, 'lo guardado coincide con el cálculo en vivo en todos los lotes'
);
select is(
  (select count(*)::int from cafe.v_lotes where estado is null or servicios_requeridos is null),
  0, 'v_lotes no devuelve estados vacíos'
);
select is(
  (select estado from cafe.v_lotes where id = pg_temp.lid('MP1')), 'en_proceso', 'v_lotes muestra el estado guardado'
);

-- Refrescar sin cambios no escribe (no ensucia updated_at).
create temp table antes as select lote_id, updated_at from cafe.lote_estado;
select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
select cafe.refrescar_estado_lote(lote_id) from cafe.lote_estado;
select is(
  (select count(*)::int from cafe.lote_estado e join antes a using (lote_id) where e.updated_at is distinct from a.updated_at),
  0, 'refrescar todos los lotes sin cambios no escribe nada'
);
select set_config('request.jwt.claims', '', true);

-- 4. Aislamiento entre clientes y roles -----------------------------------------------------------------------
select tests.autenticar_como('owner-b@estado.test');
select pg_temp.comprar_b();
select is((select count(*)::int from cafe.lote_estado), 1, 'B ve solo su lote');
select is(
  (select count(*)::int from cafe.lote_estado where tenant_id = (select id from ids where clave = 'a')),
  0, 'y ninguno de A'
);
select is((select count(*)::int from cafe.v_lotes where id = pg_temp.lid('MP1')), 0, 'v_lotes tampoco le deja ver los lotes de A');
select throws_ok(
  $$insert into cafe.lote_estado (lote_id, estado, estado_sin_entrega, peso_actual_kg, peso_actual_estimado, servicios_requeridos, servicios_completados, valor_servicios, tiene_desvio)
    values (gen_random_uuid(), 'listo', 'listo', 1, false, '{}', 0, 0, false)$$,
  '42501', null, 'la app no puede insertar en lote_estado'
);

reset role;
select tests.autenticar_como('viewer-a@estado.test');
select cmp_ok((select count(*)::int from cafe.lote_estado), '>=', 3, 'el viewer de A lee los estados de su cliente');

reset role;
select * from finish();
rollback;
