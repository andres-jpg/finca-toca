import { ingresosDelTramo } from "../lib/kpis";
import { listarDias, sumarDias, type VistaPanel } from "../lib/periodo";
import { serieIngresoPorDia } from "../lib/series";
import { getProduccionDiaria, getVentasDiarias } from "../queries/panel.queries";
import { GraficoIngreso } from "./graficos-wrappers";

/** Ingresos diarios que terminan en el último día del periodo, apilados marca propia / servicios; el acumulado va en el encabezado. */
export async function SeccionIngresos({ vista }: { vista: VistaPanel }) {
  const { desde, hasta, desdeSerie, diasSerie } = vista;
  const [ventas, filas] = await Promise.all([getVentasDiarias(desdeSerie, hasta), getProduccionDiaria(desdeSerie, hasta)]);
  const serie = serieIngresoPorDia(filas, ventas, listarDias(sumarDias(hasta, -(diasSerie - 1)), hasta));
  const acumulado = ingresosDelTramo(ventas, filas, desde, hasta).total;
  return <GraficoIngreso datos={serie} acumulado={acumulado} etiquetaAcumulado={vista.acumulado} dias={diasSerie} />;
}
