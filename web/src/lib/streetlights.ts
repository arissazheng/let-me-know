import { useSyncExternalStore } from 'react'
import rows from '../data/streetlights.json'
import { distance, gridKey, neighborKeys, type LatLng } from './geo'

/**
 * The student's campus streetlights, for the yellow glow and for scoring how lit a route is.
 * Starts with the bundled City of Berkeley data (dataset dz4s-un9u, [[lat, lng, wattage], …]);
 * other campuses load theirs with `replaceStreetlights`.
 */
export type Streetlight = { position: [number, number]; wattage: number }

let lights: Streetlight[] = []
let grid = new Map<string, LatLng[]>()
const listeners = new Set<() => void>()

export function replaceStreetlights(next: number[][]) {
  lights = next.filter((r) => r.length >= 2).map(([lat, lng, w]) => ({ position: [lng, lat], wattage: w ?? 0 }))
  grid = new Map()
  for (const [lat, lng] of next) {
    const key = gridKey({ lat, lng })
    const cell = grid.get(key) ?? []
    cell.push({ lat, lng })
    grid.set(key, cell)
  }
  listeners.forEach((l) => l())
}
replaceStreetlights(rows as number[][])

/** The current campus's lights; re-renders when they change. */
export function useStreetlights(): Streetlight[] {
  return useSyncExternalStore(
    (l) => {
      listeners.add(l)
      return () => listeners.delete(l)
    },
    () => lights,
  )
}

/** Whether there is any streetlight data for the area, so "% lit" means something. */
export const hasStreetlights = () => lights.length > 0

/** Whether any streetlight lies within `radius` meters of `point`. */
export function isLit(point: LatLng, radius = 35) {
  return neighborKeys(point).some((key) => grid.get(key)?.some((light) => distance(point, light) <= radius))
}
