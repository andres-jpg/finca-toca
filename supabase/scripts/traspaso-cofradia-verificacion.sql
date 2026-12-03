-- Sumas de control del traspaso de Cofradía. Se ejecuta en el ORIGEN y en el DESTINO (dentro de la transacción de la
-- fusión) y el .sh compara las líneas que empiezan por `v|`. Variables psql: :tenant y :excluir_email (el usuario remapeado). Solo mira las tablas que se
-- traspasan, filtradas por el tenant; nada depende de los ids de usuario (se remapean).

-- Conteo y huella de las claves primarias de cada tabla del tenant.
select format(
  'select %L || count(*) || ''|'' || coalesce(md5(string_agg(%s, '','' order by %s)), ''-'') from %s where tenant_id = %L',
  'v|' || t || '|', k.pk, k.pk, t, :'tenant')
  from unnest(array[
    'public.tenant_modulos',
    'public.terceros', 'public.articulos', 'public.tarifas', 'public.parametros',
    'public.series_consecutivo', 'public.consecutivos',
    'cafe.tipos_cafe', 'cafe.perfil_tueste_tipo', 'cafe.insumo_precios',
    'cafe.lotes', 'cafe.lote_bultos', 'cafe.lote_ediciones', 'cafe.lote_perfil_tostion',
    'cafe.procesos', 'cafe.proceso_bultos', 'cafe.baches', 'cafe.empaque_lineas', 'cafe.tostado_movimientos',
    'cafe.reaperturas', 'cafe.conversiones_presentacion', 'cafe.inventario_ajustes',
    'cafe.remisiones', 'cafe.remisiones_lotes']) as t
  cross join lateral (
    select string_agg(format('%I::text', a.attname), ' || ''/'' || ' order by array_position(i.indkey::int2[], a.attnum)) as pk
      from pg_index i
      join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any (i.indkey)
     where i.indrelid = t::regclass and i.indisprimary) k
\gexec

-- Sumas de negocio.
select 'v|tenant|' || id || '|' || vertical || '|' || estado || '|' || plan from public.tenants where id = :'tenant';
select 'v|suma_lotes_kg|' || coalesce(sum(peso_recibido_kg), 0) from cafe.lotes where tenant_id = :'tenant';
select 'v|suma_procesos_kg|' || coalesce(sum(peso_entrada_kg), 0) || '|' || coalesce(sum(peso_salida_kg), 0)
  from cafe.procesos where tenant_id = :'tenant';
select 'v|suma_remisiones_kg|' || coalesce(sum(peso_entregado_kg), 0) from cafe.remisiones where tenant_id = :'tenant';
select 'v|consecutivos|' || coalesce(string_agg(serie || ':' || anio || ':' || ultimo, ',' order by serie, anio), '-')
  from public.consecutivos where tenant_id = :'tenant';
select 'v|lotes_codigos|' || coalesce(string_agg(codigo, ',' order by codigo), '-') from cafe.lotes where tenant_id = :'tenant';
-- Miembros: por email y rol, no por id (el usuario remapeado cambia de id entre origen y destino).
select 'v|membresias|' || count(*) || '|' || coalesce(md5(string_agg(u.email || ':' || m.rol::text, ',' order by u.email)), '-')
  from public.tenant_members m join auth.users u on u.id = m.user_id where m.tenant_id = :'tenant';
-- Cliente activo: solo de los usuarios nuevos (el remapeado conserva el que ya tenía en el destino).
select 'v|cliente_activo|' || count(*) || '|' || coalesce(md5(string_agg(u.email, ',' order by u.email)), '-')
  from public.user_tenant_activo a join auth.users u on u.id = a.user_id
 where a.tenant_id = :'tenant' and u.email <> :'excluir_email';
