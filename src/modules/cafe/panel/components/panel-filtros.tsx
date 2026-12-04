import Link from "next/link";
import { cn } from "@/lib/utils";
import { describirPeriodo, etiquetaPeriodo, mesesDisponibles, PERIODOS, serializarParamsPanel, type VistaPanel } from "../lib/periodo";
import type { PeriodoPanel } from "../types";

const RUTA = "/dashboard/cafe";

const CHIP = "inline-flex min-h-11 items-center rounded-md border px-3.5 text-sm font-medium transition-colors sm:min-h-9";
const CHIP_ACTIVO = "border-stone-800 bg-stone-800 text-white";
const CHIP_INACTIVO = "border-stone-200 bg-white text-stone-600 hover:border-stone-300 hover:text-stone-900";
const CAMPO = "min-h-11 rounded-md border border-stone-200 bg-white px-2.5 text-sm text-stone-800 sm:min-h-9";

function href(periodo: PeriodoPanel): string {
  const qs = serializarParamsPanel({ periodo });
  return qs ? `${RUTA}?${qs}` : RUTA;
}

/**
 * Periodo del panel: Hoy / Semana / Mes, un mes pasado o un rango de fechas. Todo vive en la URL (se comparte) y funciona sin
 * JavaScript: los botones son enlaces y el mes y el rango son formularios GET. Elegir un mes o un rango reemplaza al botón.
 */
export function PanelFiltros({ periodo, vista, hoy }: { periodo: PeriodoPanel; vista: VistaPanel; hoy: string }) {
  const mesActivo = vista.tipo === "mes_elegido" ? vista.desde.slice(0, 7) : "";
  return (
    <div className="flex flex-col gap-2 lg:items-end">
      <nav aria-label="Periodo" className="flex flex-wrap gap-1.5">
        {PERIODOS.map((p) => (
          <Link
            key={p}
            href={href(p)}
            aria-current={!vista.personalizada && periodo === p ? "page" : undefined}
            className={cn(CHIP, !vista.personalizada && periodo === p ? CHIP_ACTIVO : CHIP_INACTIVO)}
          >
            {etiquetaPeriodo(p)}
          </Link>
        ))}
      </nav>

      <div className="flex flex-wrap items-end gap-2">
        <form method="get" action={RUTA} aria-label="Filtrar por mes" className="flex items-end gap-1.5">
          <label className="flex flex-col gap-0.5 text-xs font-medium text-stone-500">
            Mes
            <select name="mes" defaultValue={mesActivo} className={cn(CAMPO, "min-w-44")}>
              <option value="" disabled>
                Elegir mes…
              </option>
              {mesesDisponibles(hoy).map((m) => (
                <option key={m.valor} value={m.valor}>
                  {m.texto}
                </option>
              ))}
            </select>
          </label>
          <button type="submit" className={cn(CHIP, vista.tipo === "mes_elegido" ? CHIP_ACTIVO : CHIP_INACTIVO)}>
            Ver mes
          </button>
        </form>

        <form method="get" action={RUTA} aria-label="Filtrar por rango de fechas" className="flex flex-wrap items-end gap-1.5">
          <label className="flex flex-col gap-0.5 text-xs font-medium text-stone-500">
            Desde
            <input type="date" name="desde" required max={hoy} defaultValue={vista.tipo === "rango" ? vista.desde : ""} className={CAMPO} />
          </label>
          <label className="flex flex-col gap-0.5 text-xs font-medium text-stone-500">
            Hasta
            <input type="date" name="hasta" required max={hoy} defaultValue={vista.tipo === "rango" ? vista.hasta : ""} className={CAMPO} />
          </label>
          <button type="submit" className={cn(CHIP, vista.tipo === "rango" ? CHIP_ACTIVO : CHIP_INACTIVO)}>
            Ver rango
          </button>
        </form>
      </div>

      {vista.personalizada && (
        <p className="text-xs text-stone-500">
          Mostrando {describirPeriodo(vista.desde, vista.hasta)}.{" "}
          <Link href={RUTA} className="font-medium text-stone-700 underline underline-offset-2">
            Volver al mes en curso
          </Link>
        </p>
      )}
    </div>
  );
}
