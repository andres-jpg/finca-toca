import { fechaCorta } from "../../lotes/lib/formato";
import type { LineaPanel, PeriodoPanel } from "../types";

// Periodo del panel de gerencia, en la URL (`?periodo=semana`). Funciones puras: «hoy» llega como parámetro (el servidor lo
// calcula con la zona del cliente; aquí nunca se mira el reloj) y las fechas se suman con aritmética de calendario UTC, sin
// pasar por la zona del navegador.

export const PERIODOS: readonly PeriodoPanel[] = ["hoy", "semana", "mes"];
export const LINEAS_PANEL: readonly LineaPanel[] = ["marca_propia", "trilla", "maquila"];
export const PERIODO_POR_DEFECTO: PeriodoPanel = "mes";

const ETIQUETA_PERIODO: Readonly<Record<PeriodoPanel, string>> = { hoy: "Hoy", semana: "Semana", mes: "Mes" };
const ETIQUETA_LINEA: Readonly<Record<LineaPanel, string>> = { marca_propia: "Marca propia", trilla: "Trilla", maquila: "Maquila" };

export const etiquetaPeriodo = (p: PeriodoPanel): string => ETIQUETA_PERIODO[p];
export const etiquetaLinea = (l: LineaPanel): string => ETIQUETA_LINEA[l];

export interface ParamsPanel {
  periodo: PeriodoPanel;
}

type Param = string | string[] | undefined;

/** Lee `periodo`; lo inválido se descarta en silencio (una URL vieja, con `linea` o `desde`, no debe romper el panel). Por defecto: el mes. */
export function parsearParamsPanel(entrada: Record<string, Param>): ParamsPanel {
  const v = entrada.periodo;
  const periodo = (Array.isArray(v) ? v[0] : v)?.trim();
  return { periodo: (PERIODOS as readonly string[]).includes(periodo ?? "") ? (periodo as PeriodoPanel) : PERIODO_POR_DEFECTO };
}

const UN_DIA = 86_400_000;
const aMs = (ymd: string): number => {
  const [a, m, d] = ymd.split("-").map(Number);
  return Date.UTC(a, m - 1, d);
};
const aYmd = (ms: number): string => {
  const f = new Date(ms);
  return `${f.getUTCFullYear()}-${String(f.getUTCMonth() + 1).padStart(2, "0")}-${String(f.getUTCDate()).padStart(2, "0")}`;
};

/** `ymd` más `n` días (negativo para restar). */
export function sumarDias(ymd: string, n: number): string {
  return aYmd(aMs(ymd) + n * UN_DIA);
}

/**
 * Inicio de «todo el histórico» para `costo_libra_panel`: la base admite rangos de hasta 731 días (`cafe.rango_panel`), así que no vale
 * una fecha fija como 2000-01-01 (la función respondía `datos_invalidos` y el panel y el inventario caían en cuanto había una venta).
 * Son 730 días hasta hoy: el costo de lo vendido en los últimos dos años.
 */
export function desdeHistorico(hoy: string): string {
  return sumarDias(hoy, -730);
}

/** Días entre dos fechas, contando ambas (`2026-03-09`→`2026-03-09` = 1). */
export function diasInclusivos(desde: string, hasta: string): number {
  return Math.round((aMs(hasta) - aMs(desde)) / UN_DIA) + 1;
}

/** Lunes de la semana de `ymd` (la semana empieza en lunes). */
export function lunesDe(ymd: string): string {
  const dia = new Date(aMs(ymd)).getUTCDay(); // 0 = domingo
  return sumarDias(ymd, -((dia + 6) % 7));
}

/** Todos los días del rango, en orden. */
export function listarDias(desde: string, hasta: string): string[] {
  return Array.from({ length: Math.max(0, diasInclusivos(desde, hasta)) }, (_, i) => sumarDias(desde, i));
}

/** Cuántos días tiene el mes de `ymd` (28 a 31). */
export function diasDelMes(ymd: string): number {
  const [a, m] = ymd.split("-").map(Number);
  return new Date(Date.UTC(a, m, 0)).getUTCDate();
}

const MESES = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"];

/** Nombre del mes de `ymd` en minúscula: `2026-03-11` → `marzo`. */
export function nombreMes(ymd: string): string {
  return MESES[Number(ymd.split("-")[1]) - 1] ?? "";
}

export interface RangoPanel {
  desde: string;
  hasta: string;
}

/** Hoy = el día; semana = del lunes a hoy; mes = del día 1 a hoy. */
export function resolverPeriodo(periodo: PeriodoPanel, hoy: string): RangoPanel {
  switch (periodo) {
    case "semana":
      return { desde: lunesDe(hoy), hasta: hoy };
    case "mes":
      return { desde: `${hoy.slice(0, 7)}-01`, hasta: hoy };
    default:
      return { desde: hoy, hasta: hoy };
  }
}

/**
 * El tramo equivalente anterior, para decir «+4,2 % vs. septiembre»: ayer; la semana pasada hasta el mismo día de la semana;
 * el mes pasado hasta el mismo día del mes (o su último día si es más corto). Compara lo mismo con lo mismo: el mes en curso
 * no se mide contra un mes entero.
 */
export function periodoAnterior(periodo: PeriodoPanel, hoy: string): RangoPanel {
  const { desde, hasta } = resolverPeriodo(periodo, hoy);
  if (periodo === "mes") {
    const anterior = sumarDias(desde, -1); // último día del mes pasado
    const primero = `${anterior.slice(0, 7)}-01`;
    const dia = Math.min(Number(hasta.slice(8, 10)), diasDelMes(anterior));
    return { desde: primero, hasta: `${anterior.slice(0, 7)}-${String(dia).padStart(2, "0")}` };
  }
  const dias = diasInclusivos(desde, hasta);
  const atras = periodo === "semana" ? 7 : 1;
  return { desde: sumarDias(desde, -atras), hasta: sumarDias(desde, -atras + dias - 1) };
}

/** Cómo se llama el tramo anterior en la frase de variación: «septiembre», «la semana pasada», «ayer». */
export function etiquetaAnterior(periodo: PeriodoPanel, hoy: string): string {
  if (periodo === "mes") return nombreMes(periodoAnterior("mes", hoy).desde);
  return periodo === "semana" ? "la semana pasada" : "ayer";
}

/** El periodo en palabras: «29/10/2026» o «26/10/2026 – 29/10/2026». */
export function describirPeriodo(desde: string, hasta: string): string {
  return desde === hasta ? fechaCorta(desde) : `${fechaCorta(desde)} – ${fechaCorta(hasta)}`;
}

/** El query string del panel (sin `?`): solo lo que se aparta del valor por defecto. */
export function serializarParamsPanel(params: Partial<ParamsPanel>): string {
  const p = new URLSearchParams();
  if (params.periodo && params.periodo !== PERIODO_POR_DEFECTO) p.set("periodo", params.periodo);
  return p.toString();
}

/** Títulos de sección que dependen del periodo: «Producción del mes», «Producción de la semana», «Producción de hoy». */
export function deLaPeriodo(periodo: PeriodoPanel): string {
  return periodo === "mes" ? "del mes" : periodo === "semana" ? "de la semana" : "de hoy";
}

// ── Filtro por mes y por rango de fechas ────────────────────────────────────────────────────────────────────────────────
// `?mes=2026-11` o `?desde=2026-11-01&hasta=2026-11-15` sustituyen a Hoy / Semana / Mes. Todo lo del panel (KPIs, gráfico,
// mezcla, costo, producción, proveedores y exportación) sale de la misma vista resuelta. «Para decidir hoy» es una foto de ahora
// y no se filtra.

/** Máximo de días de un rango elegido: las series cubren además el tramo anterior y la base admite 731 días. */
export const MAX_DIAS_RANGO = 365;

export interface FiltroPersonalizado {
  mes: string | null;
  desde: string | null;
  hasta: string | null;
}

const esFecha = (v: string | undefined): v is string => !!v && /^\d{4}-\d{2}-\d{2}$/.test(v) && aYmd(aMs(v)) === v;
const primero = (v: Param): string | undefined => (Array.isArray(v) ? v[0] : v)?.trim();

/** Lee `mes`, `desde` y `hasta`; lo inválido se descarta en silencio. El rango pide las dos fechas y `desde <= hasta`. */
export function parsearFiltroPersonalizado(entrada: Record<string, Param>): FiltroPersonalizado {
  const mes = primero(entrada.mes);
  const desde = primero(entrada.desde);
  const hasta = primero(entrada.hasta);
  const rangoOk = esFecha(desde) && esFecha(hasta) && desde <= hasta;
  return {
    mes: mes && /^\d{4}-(0[1-9]|1[0-2])$/.test(mes) ? mes : null,
    desde: rangoOk ? desde! : null,
    hasta: rangoOk ? hasta! : null,
  };
}

export type TipoVista = PeriodoPanel | "mes_elegido" | "rango";

/** Todo lo que el panel necesita saber del periodo elegido: el rango, su tramo anterior y los textos que dependen de él. */
export interface VistaPanel extends RangoPanel {
  tipo: TipoVista;
  anterior: RangoPanel;
  /** «septiembre», «la semana pasada», «ayer», «el periodo anterior». */
  etiquetaAnterior: string;
  /** «del mes», «de la semana», «de hoy», «de noviembre», «del periodo». */
  deLa: string;
  /** «Acumulado del mes», «Acumulado de noviembre»… */
  acumulado: string;
  /** «en el mes», «en noviembre», «en el periodo». */
  etiquetaEn: string;
  /** Subtítulo de la página: «diciembre de 2026», «noviembre de 2025», «Rango elegido». */
  titulo: string;
  /** Días del gráfico diario, que termina en `hasta`. */
  diasSerie: number;
  /** El filtro es un mes o un rango, no uno de los botones Hoy / Semana / Mes. */
  personalizada: boolean;
  /** Desde dónde pedir las series diarias: cubre el tramo anterior, el periodo y los días del gráfico. */
  desdeSerie: string;
}

const ultimoDiaDelMes = (mes: string): string => `${mes}-${String(diasDelMes(`${mes}-01`)).padStart(2, "0")}`;
const anioDe = (ymd: string): string => ymd.slice(0, 4);

function mesAnteriorDe({ desde, hasta }: RangoPanel): RangoPanel {
  const fin = sumarDias(desde, -1);
  const dia = Math.min(Number(hasta.slice(8, 10)), diasDelMes(fin));
  return { desde: `${fin.slice(0, 7)}-01`, hasta: `${fin.slice(0, 7)}-${String(dia).padStart(2, "0")}` };
}

function armarVista(base: Pick<VistaPanel, "tipo" | "desde" | "hasta" | "anterior" | "etiquetaAnterior" | "deLa" | "acumulado" | "etiquetaEn" | "titulo" | "personalizada">): VistaPanel {
  const dias = diasInclusivos(base.desde, base.hasta);
  // Hoy / semana / mes en curso conservan los 14 días de siempre; un mes o rango elegido muestra sus días (entre 14 y 31).
  const diasSerie = base.personalizada ? Math.min(31, Math.max(14, dias)) : 14;
  const fin = base.hasta;
  const desdeSerie = [base.anterior.desde, base.desde, sumarDias(fin, -(diasSerie - 1))].sort()[0];
  return { ...base, diasSerie, desdeSerie };
}

/**
 * Resuelve el periodo del panel. Prioridad: rango (`desde`+`hasta`) > mes (`mes`) > botón (`periodo`). El futuro se recorta a hoy,
 * un rango de más de `MAX_DIAS_RANGO` días conserva su final, y el mes en curso es el botón «Mes».
 */
export function resolverVista(periodo: PeriodoPanel, filtro: FiltroPersonalizado, hoy: string): VistaPanel {
  if (filtro.desde && filtro.hasta && filtro.desde <= hoy) {
    const hasta = filtro.hasta > hoy ? hoy : filtro.hasta;
    const desde = diasInclusivos(filtro.desde, hasta) > MAX_DIAS_RANGO ? sumarDias(hasta, -(MAX_DIAS_RANGO - 1)) : filtro.desde;
    const dias = diasInclusivos(desde, hasta);
    return armarVista(
      {
        tipo: "rango",
        desde,
        hasta,
        anterior: { desde: sumarDias(desde, -dias), hasta: sumarDias(desde, -1) },
        etiquetaAnterior: "el periodo anterior",
        deLa: "del periodo",
        acumulado: "Acumulado del periodo",
        etiquetaEn: "en el periodo",
        titulo: "Rango elegido",
        personalizada: true,
      }
    );
  }
  if (filtro.mes && filtro.mes < hoy.slice(0, 7)) {
    const rango = { desde: `${filtro.mes}-01`, hasta: ultimoDiaDelMes(filtro.mes) };
    const anterior = mesAnteriorDe(rango);
    const nombre = nombreMes(rango.desde);
    const sufijo = anioDe(rango.desde) === anioDe(hoy) ? "" : ` de ${anioDe(rango.desde)}`;
    return armarVista(
      {
        tipo: "mes_elegido",
        ...rango,
        anterior,
        etiquetaAnterior: nombreMes(anterior.desde),
        deLa: `de ${nombre}${sufijo}`,
        acumulado: `Acumulado de ${nombre}${sufijo}`,
        etiquetaEn: `en ${nombre}${sufijo}`,
        titulo: `${nombre} de ${anioDe(rango.desde)}`,
        personalizada: true,
      },
    );
  }
  const periodoFinal: PeriodoPanel = filtro.mes === hoy.slice(0, 7) && !filtro.desde ? "mes" : periodo;
  const { desde, hasta } = resolverPeriodo(periodoFinal, hoy);
  return armarVista(
    {
      tipo: periodoFinal,
      desde,
      hasta,
      anterior: periodoAnterior(periodoFinal, hoy),
      etiquetaAnterior: etiquetaAnterior(periodoFinal, hoy),
      deLa: deLaPeriodo(periodoFinal),
      acumulado: { hoy: "Acumulado de hoy", semana: "Acumulado de la semana", mes: "Acumulado del mes" }[periodoFinal],
      etiquetaEn: periodoFinal === "mes" ? "en el mes" : periodoFinal === "semana" ? "en la semana" : "hoy",
      titulo: `${nombreMes(hoy)} de ${anioDe(hoy)}`,
      personalizada: false,
    },
  );
}

/** Los últimos `n` meses hasta el de `hoy` (más reciente primero), para el selector: `{ valor: "2026-11", texto: "Noviembre de 2026" }`. */
export function mesesDisponibles(hoy: string, n = 24): { valor: string; texto: string }[] {
  const salida: { valor: string; texto: string }[] = [];
  let a = Number(hoy.slice(0, 4));
  let m = Number(hoy.slice(5, 7));
  for (let i = 0; i < n; i++) {
    const nombre = nombreMes(`${a}-${String(m).padStart(2, "0")}-01`);
    salida.push({ valor: `${a}-${String(m).padStart(2, "0")}`, texto: `${nombre.charAt(0).toUpperCase()}${nombre.slice(1)} de ${a}` });
    m -= 1;
    if (m === 0) {
      m = 12;
      a -= 1;
    }
  }
  return salida;
}
