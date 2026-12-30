-- Parte SQL de la fusión del traspaso de Cofradía. La incluye `traspaso-cofradia.sh` DENTRO de su transacción (con
-- `session_replication_role = replica`, así que las FK no se comprueban al insertar): aquí se comprueban a mano.
-- Variable psql: :tenant.

-- 1. Referencias huérfanas. Mira todas las FK de las tablas del tenant (incluidas las que apuntan a auth.users, que
--    es donde se nota un remapeo de usuario mal hecho) y para cada una cuenta filas del tenant sin padre.
select format(
  'select ''HUERFANA|'' || %L || ''|'' || %L || ''|'' || count(*) from %s c where c.tenant_id = %L %s and not exists (select 1 from %s p where %s) having count(*) > 0',
  c.conrelid::regclass, c.conname, c.conrelid::regclass, :'tenant',
  (select ' and ' || string_agg(format('c.%I is not null', a.attname), ' and ')
     from pg_attribute a where a.attrelid = c.conrelid and a.attnum = any (c.conkey)),
  c.confrelid::regclass,
  (select string_agg(format('c.%I = p.%I', ca.attname, pa.attname), ' and ' order by k.ord)
     from unnest(c.conkey, c.confkey) with ordinality as k(ck, fk, ord)
     join pg_attribute ca on ca.attrelid = c.conrelid and ca.attnum = k.ck
     join pg_attribute pa on pa.attrelid = c.confrelid and pa.attnum = k.fk))
  from pg_constraint c
 where c.contype = 'f'
   and c.conrelid::regclass::text in (
     'public.tenant_modulos', 'public.tenant_members', 'public.user_tenant_activo',
     'public.terceros', 'public.articulos', 'public.tarifas', 'public.parametros',
     'public.series_consecutivo', 'public.consecutivos',
     'cafe.tipos_cafe', 'cafe.perfil_tueste_tipo', 'cafe.insumo_precios',
     'cafe.lotes', 'cafe.lote_bultos', 'cafe.lote_ediciones', 'cafe.lote_perfil_tostion',
     'cafe.procesos', 'cafe.proceso_bultos', 'cafe.baches', 'cafe.empaque_lineas', 'cafe.tostado_movimientos',
     'cafe.reaperturas', 'cafe.conversiones_presentacion', 'cafe.inventario_ajustes',
     'cafe.remisiones', 'cafe.remisiones_lotes')
\gexec

-- 2. Sumas de control (las mismas que en el origen).
\i :verificacion
