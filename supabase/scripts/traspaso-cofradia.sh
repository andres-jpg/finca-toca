#!/usr/bin/env bash
# Traspaso de los datos de Cofradía: blue-pre (origen) → producción (destino).
#
#   ORIGEN_URL=postgresql://…  DESTINO_URL=postgresql://…  ./traspaso-cofradia.sh            # ENSAYO (por defecto)
#   ORIGEN_URL=… DESTINO_URL=… MODO=ejecutar ./traspaso-cofradia.sh                           # escribe de verdad
#
# Las cadenas de conexión llegan SOLO por variables de entorno: no se escriben en ficheros ni en el historial del repo.
#
# Qué hace
#   1. Comprueba origen y destino (mismas migraciones, el tenant no choca, ningún email de usuario ajeno).
#   2. Copia a un esquema temporal `traspaso` del destino las filas del tenant (COPY, con el usuario viejo ya remapeado
#      al nuevo en TODAS las columnas con FK a auth.users, que se descubren en el catálogo).
#   3. En UNA transacción, con `session_replication_role = replica` (sin triggers: ni auditoría, ni consecutivos, ni
#      validaciones de saldo) inserta con `on conflict do nothing`, así que se puede repetir sin duplicar.
#   4. Recalcula `cafe.lote_estado` con la función de la app, comprueba que no queda ninguna FK huérfana y compara
#      conteos y sumas de control con el origen (`traspaso-cofradia.sql`).
#   5. MODO=ensayo hace ROLLBACK; MODO=ejecutar hace COMMIT. El esquema temporal se borra en ambos casos.
#
# NO se traspasa (decidido): audit.log, public.movimientos_inventario, cafe.ventas, cafe.venta_lineas (todo es de
# noviembre y se cargará con el resto de noviembre) ni cafe.lote_estado (se recalcula).
#
# Requiere `psql` (brew install libpq). Si no está, usa el del contenedor local (solo para ensayos con bases locales:
# dentro del contenedor el puerto de Postgres es el 5432).
set -euo pipefail

: "${ORIGEN_URL:?falta ORIGEN_URL}"
: "${DESTINO_URL:?falta DESTINO_URL}"
TENANT="${TENANT_ID:-8f20173e-8e46-45e4-9e7b-34767b2adc7e}"
USER_VIEJO="${USER_VIEJO:-f21eb735-e016-4fef-8f2e-6ae1666d4a1c}"   # andrescovg@gmail.com en blue-pre
USER_NUEVO="${USER_NUEVO:-83222686-33e3-4d60-a954-48e4f62185a7}"   # el mismo usuario en producción
MODO="${MODO:-ensayo}"
NUEVO_NOMBRE="${NUEVO_NOMBRE:-}"   # opcional: renombrar el cliente al traspasarlo
NUEVO_SLUG="${NUEVO_SLUG:-}"
# libpq de Homebrew es «keg-only»: psql no queda en el PATH por defecto.
export PATH="/opt/homebrew/opt/libpq/bin:/usr/local/opt/libpq/bin:$PATH"
AQUI="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
limpiar() { rm -rf "$TMP"; psqlx "$DESTINO_URL" -c "set client_min_messages = warning; drop schema if exists traspaso cascade" >/dev/null 2>&1 || true; }
trap limpiar EXIT

case "$MODO" in ensayo|ejecutar) ;; *) echo "MODO debe ser ensayo o ejecutar" >&2; exit 2;; esac

psqlx() {
  local url="$1"; shift
  if command -v psql >/dev/null 2>&1; then
    psql "$url" -X -q -v ON_ERROR_STOP=1 "$@"
  else
    docker exec -i "${PG_CONTAINER:-supabase_db_finca-toca}" psql "$url" -X -q -v ON_ERROR_STOP=1 "$@"
  fi
}
orig() { psqlx "$ORIGEN_URL" "$@"; }
dest() { psqlx "$DESTINO_URL" "$@"; }

# Con el psql del contenedor los ficheros hay que llevarlos dentro.
if command -v psql >/dev/null 2>&1; then
  DIR_SQL="$AQUI"
else
  CONT="${PG_CONTAINER:-supabase_db_finca-toca}"; DIR_SQL=/tmp/trs_scripts
  docker exec "$CONT" mkdir -p "$DIR_SQL"; docker cp "$AQUI/." "$CONT:$DIR_SQL/" >/dev/null
fi
fichero() {  # url fichero_local [opciones…] → ejecuta el fichero (lo copia al contenedor si hace falta)
  local url="$1" f="$2"; shift 2
  if [ "$DIR_SQL" != "$AQUI" ]; then docker cp "$f" "$CONT:$DIR_SQL/$(basename "$f")" >/dev/null; f="$DIR_SQL/$(basename "$f")"; fi
  psqlx "$url" "$@" -f "$f"
}

# Tablas del tenant, en orden de dependencia (con FK desactivadas el orden no es obligatorio, pero se mantiene).
TABLAS=(
  public.tenant_modulos public.tenant_members public.user_tenant_activo
  public.terceros public.articulos public.tarifas public.parametros public.series_consecutivo public.consecutivos
  cafe.tipos_cafe cafe.perfil_tueste_tipo cafe.insumo_precios
  cafe.lotes cafe.lote_bultos cafe.lote_ediciones cafe.lote_perfil_tostion
  cafe.procesos cafe.proceso_bultos cafe.baches cafe.empaque_lineas cafe.tostado_movimientos
  cafe.reaperturas cafe.conversiones_presentacion cafe.inventario_ajustes
  cafe.remisiones cafe.remisiones_lotes
)
MIEMBROS="select user_id from public.tenant_members where tenant_id = '$TENANT' and user_id <> '$USER_VIEJO'"

echo "== Traspaso Cofradía · modo: $MODO · tenant: $TENANT"

# 1. Comprobaciones previas -------------------------------------------------------------------------------------
n_o=$(orig -At -c "select count(*) from supabase_migrations.schema_migrations")
n_d=$(dest -At -c "select count(*) from supabase_migrations.schema_migrations")
[ "$n_o" = "$n_d" ] || { echo "ABORTO: migraciones distintas (origen $n_o, destino $n_d)"; exit 1; }
echo "migraciones: $n_o en ambos"

[ "$(orig -At -c "select count(*) from public.tenants where id = '$TENANT'")" = 1 ] || { echo "ABORTO: el tenant no existe en el origen"; exit 1; }

# Un email del origen que ya exista en el destino con OTRO id rompería el login (salvo el usuario que se remapea).
conflictos=$(orig -At -c "select email from auth.users where id in ($MIEMBROS) order by 1" | while read -r e; do
  [ -n "$e" ] || continue
  dest -At -c "select '$e' from auth.users where lower(email) = lower('$e')" ; done)
[ -z "$conflictos" ] || echo "AVISO: ya existen en el destino (se respetan, no se copian): $conflictos"
EMAIL_REMAP=$(orig -At -c "select email from auth.users where id = '$USER_VIEJO'")
echo "usuario remapeado: $EMAIL_REMAP · $USER_VIEJO -> $USER_NUEVO (debe existir en el destino)"
[ "$(dest -At -c "select count(*) from auth.users where id = '$USER_NUEVO'")" = 1 ] || { echo "ABORTO: $USER_NUEVO no existe en el destino"; exit 1; }

# 2. Columnas y filtros -----------------------------------------------------------------------------------------
columnas() {  # url esquema tabla → columnas no generadas, separadas por coma
  psqlx "$1" -At -c "select string_agg(quote_ident(column_name), ',' order by ordinal_position)
    from information_schema.columns where table_schema = '$2' and table_name = '$3' and is_generated = 'NEVER'"
}
comunes() {  # esquema tabla → columnas presentes en origen y destino, en orden del destino
  local o d; o=",$(columnas "$ORIGEN_URL" "$1" "$2"),"; d=$(columnas "$DESTINO_URL" "$1" "$2")
  local out="" c
  IFS=',' read -ra arr <<< "$d"
  for c in "${arr[@]}"; do case "$o" in *",$c,"*) out="${out:+$out,}$c";; esac; done
  echo "$out"
}
cols_auth() {  # columnas de la tabla con FK a auth.users (origen)
  orig -At -c "select coalesce(string_agg(distinct a.attname, ' '), '') from pg_constraint c
    join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
    where c.contype = 'f' and c.confrelid = 'auth.users'::regclass and c.conrelid = '$1.$2'::regclass"
}
seleccion() {  # esquema tabla columnas → lista del SELECT con el usuario viejo cambiado por el nuevo
  local esq="$1" tab="$2" cols="$3" auth out="" c
  auth=" $(cols_auth "$esq" "$tab") "
  IFS=',' read -ra arr <<< "$cols"
  for c in "${arr[@]}"; do
    local cc="${c//\"/}"
    case "$auth" in
      *" $cc "*) out="${out:+$out,}case when $c = '$USER_VIEJO' then '$USER_NUEVO'::uuid else $c end as $c";;
      *) out="${out:+$out,}$c";;
    esac
  done
  echo "$out"
}

# 3. Esquema temporal en el destino y COPY ----------------------------------------------------------------------
dest -c "drop schema if exists traspaso cascade; create schema traspaso;"
: > "$TMP/merge.sql"
echo "begin;" >> "$TMP/merge.sql"
echo "set local session_replication_role = replica;" >> "$TMP/merge.sql"

cargar() {  # indice esquema tabla filtro [sobrescritura de selección]
  local i="$1" esq="$2" tab="$3" filtro="$4" cols sel n
  cols=$(comunes "$esq" "$tab")
  sel="${5:-$(seleccion "$esq" "$tab" "$cols")}"
  dest -c "create table traspaso.t_$i as select $cols from $esq.$tab with no data;"
  orig -c "\\copy (select $sel from $esq.$tab where $filtro) to stdout with (format csv)" \
    | dest -c "\\copy traspaso.t_$i ($cols) from stdin with (format csv)"
  n=$(dest -At -c "select count(*) from traspaso.t_$i")
  printf "  %-34s %6s filas\n" "$esq.$tab" "$n"
  echo "insert into $esq.$tab ($cols) overriding system value select $cols from traspaso.t_$i on conflict do nothing;" >> "$TMP/merge.sql"
}

echo "== Copiando al esquema temporal del destino"
# Usuarios: los miembros del tenant, menos el que ya existe en el destino con otro id.
cargar 100 auth users "id in ($MIEMBROS)"
cargar 101 auth identities "user_id in ($MIEMBROS)"

# El cliente (con renombrado opcional).
cols_t=$(comunes public tenants)
sel_t=$(seleccion public tenants "$cols_t")
[ -z "$NUEVO_NOMBRE" ] || sel_t=$(echo "$sel_t" | sed -E "s/(^|,)nombre(,|$)/\1'${NUEVO_NOMBRE//\'/\'\'}' as nombre\2/")
[ -z "$NUEVO_SLUG" ]   || sel_t=$(echo "$sel_t" | sed -E "s/(^|,)slug(,|$)/\1'${NUEVO_SLUG//\'/\'\'}' as slug\2/")
cargar 0 public tenants "id = '$TENANT'" "$sel_t"

i=1
for t in "${TABLAS[@]}"; do
  filtro="tenant_id = '$TENANT'"
  # El cliente activo del usuario que ya existe en el destino NO se toca: seguiría entrando a su cliente de siempre.
  [ "$t" != public.user_tenant_activo ] || filtro="$filtro and user_id <> '$USER_VIEJO'"
  cargar "$i" "${t%%.*}" "${t#*.}" "$filtro"
  i=$((i+1))
done

# 4. Fusión en una transacción ----------------------------------------------------------------------------------
cat >> "$TMP/merge.sql" <<SQL
-- lote_estado se recalcula con la función de la app (no se copia).
select cafe.refrescar_estado_lote(id) from cafe.lotes where tenant_id = '$TENANT';
\\set tenant '$TENANT'
\\set excluir_email '$EMAIL_REMAP'
\\set verificacion '$DIR_SQL/traspaso-cofradia-verificacion.sql'
\\i $DIR_SQL/traspaso-cofradia.sql
SQL
if [ "$MODO" = ejecutar ]; then echo "commit;" >> "$TMP/merge.sql"; else echo "rollback;" >> "$TMP/merge.sql"; fi

echo "== Fusionando en el destino ($MODO)"
fichero "$DESTINO_URL" "$TMP/merge.sql" -A -t > "$TMP/verif_destino.txt"
grep -E '^(HUERFANA|ERROR)' "$TMP/verif_destino.txt" && { echo "ABORTO: hay referencias huérfanas"; dest -c "set client_min_messages = warning; drop schema if exists traspaso cascade;"; exit 1; } || true

# 5. Verificación contra el origen -------------------------------------------------------------------------------
psqlx "$ORIGEN_URL" -A -t -v tenant="$TENANT" -v excluir_email="$EMAIL_REMAP" -f "$DIR_SQL/traspaso-cofradia-verificacion.sql" > "$TMP/verif_origen.txt"
grep -E '^v\|' "$TMP/verif_destino.txt" | sort > "$TMP/d.txt" || true
grep -E '^v\|' "$TMP/verif_origen.txt"  | sort > "$TMP/o.txt" || true
dest -c "set client_min_messages = warning; drop schema if exists traspaso cascade;"

echo "== Verificación (origen vs destino)"
if diff -u "$TMP/o.txt" "$TMP/d.txt" > "$TMP/dif.txt"; then
  echo "TODO COINCIDE: $(wc -l < "$TMP/o.txt" | tr -d ' ') comprobaciones iguales"
else
  echo "DIFERENCIAS:"; cat "$TMP/dif.txt"; exit 1
fi
[ "$MODO" = ejecutar ] && echo "== HECHO: datos escritos en el destino" || echo "== ENSAYO: se deshizo la transacción, no se escribió nada"
