import { HeatmapLayer } from '@deck.gl/aggregation-layers'
import { GoogleMapsOverlay } from '@deck.gl/google-maps'
import { Marker, Polyline, useMap } from '@vis.gl/react-google-maps'
import { useEffect, useMemo, useRef, useState } from 'react'
import { colors } from '../lib/config'
import { groupReports, type PopulationCell, type Report } from '../lib/data'
import type { LatLng } from '../lib/geo'
import type { SafeRoute } from '../lib/routing'
import { useStreetlights, type Streetlight } from '../lib/streetlights'

/** Opacity rises with density: sparse areas stay see-through, only dense clusters are fully saturated. */
function glowRange([r, g, b]: readonly [number, number, number], alphas = [20, 60, 105, 150, 200, 245]) {
  return alphas.map((a) => [r, g, b, a] as [number, number, number, number])
}

/** Yellow streetlight glow and blue student-population glow, drawn with deck.gl over the Google map. */
export function GlowLayers({
  cells,
  showLights,
  showPopulation,
  dimmed = false,
}: {
  cells: PopulationCell[]
  showLights: boolean
  showPopulation: boolean
  /** Fainter glows while navigating, so the route stays readable at street level. */
  dimmed?: boolean
}) {
  const map = useMap()
  const overlay = useRef<GoogleMapsOverlay | null>(null)

  const [ready, setReady] = useState(false)

  useEffect(() => {
    if (!map) return
    const instance = new GoogleMapsOverlay({ interleaved: false })
    let attached = false
    // Google Maps adds overlays asynchronously, so an overlay detached right after attaching
    // (React StrictMode's mount → unmount → mount) still gets onAdd with no map and throws.
    // Deferring by a tick means that throwaway first mount never touches the map. We also wait
    // for the rendering type, or deck.gl leaves its own 'renderingtype_changed' listener behind.
    const attach = () => {
      attached = true
      instance.setMap(map)
      overlay.current = instance
      setReady(true)
    }
    let listener: google.maps.MapsEventListener | null = null
    const timer = setTimeout(() => {
      if (map.getRenderingType() === google.maps.RenderingType.UNINITIALIZED) {
        listener = map.addListener('renderingtype_changed', () => {
          listener?.remove()
          listener = null
          attach()
        })
      } else {
        attach()
      }
    }, 0)
    return () => {
      clearTimeout(timer)
      listener?.remove()
      if (attached) instance.setMap(null)
      instance.finalize()
      overlay.current = null
      setReady(false)
    }
  }, [map])

  const streetlights = useStreetlights()
  const layers = useMemo(
    () => [
      new HeatmapLayer<Streetlight>({
        id: 'streetlights',
        data: streetlights,
        visible: showLights && streetlights.length > 0,
        opacity: dimmed ? 0.35 : 1,
        getPosition: (d) => d.position,
        getWeight: (d) => Math.max(d.wattage, 20) / 50,
        radiusPixels: 45,
        threshold: 0.02,
        // Lamps are spread evenly, so start the yellow ramp higher than the student glow's.
        colorRange: glowRange(colors.lightYellow, [50, 95, 140, 180, 215, 245]),
      }),
      new HeatmapLayer<PopulationCell>({
        id: 'population',
        data: cells,
        visible: showPopulation,
        opacity: dimmed ? 0.5 : 1,
        getPosition: (d) => [d.lng, d.lat],
        getWeight: (d) => d.weight,
        radiusPixels: 50,
        threshold: 0.02,
        colorRange: glowRange(colors.populationBlue),
      }),
    ],
    [cells, streetlights, showLights, showPopulation, dimmed],
  )

  useEffect(() => {
    overlay.current?.setProps({ layers })
  }, [layers, ready])

  return null
}

/** F3: a red pin per live report. */
/** A red map pin with room for a count in its head. */
const countPin =
  'data:image/svg+xml;utf8,' +
  encodeURIComponent(
    '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="43" viewBox="0 0 36 48"><path d="M18 1.5C9 1.5 1.5 8.6 1.5 17.5 1.5 29.6 18 46.5 18 46.5s16.5-16.9 16.5-29C34.5 8.6 27 1.5 18 1.5Z" fill="#ff3b30" stroke="#fff" stroke-width="2"/></svg>',
  )

/** F3: a red pin per incident; reports that are probably the same incident share a pin with a count. */
export function ReportPins({ reports, onSelect }: { reports: Report[]; onSelect: (group: Report[]) => void }) {
  const groups = useMemo(() => groupReports(reports), [reports])
  return (
    <>
      {groups.map((group) => {
        const position = {
          lat: group.reduce((sum, r) => sum + r.lat, 0) / group.length,
          lng: group.reduce((sum, r) => sum + r.lng, 0) / group.length,
        }
        const key = group.map((r) => r.id).sort().join(',')
        return group.length > 1 ? (
          <Marker
            key={key}
            position={position}
            onClick={() => onSelect(group)}
            zIndex={2}
            title={`${group.length} reports, probably the same incident`}
            label={{ text: String(group.length), color: '#fff', fontSize: '14px', fontWeight: '700' }}
            icon={{ url: countPin, scaledSize: new google.maps.Size(32, 43), labelOrigin: new google.maps.Point(16, 15) }}
          />
        ) : (
          <Marker key={key} position={position} onClick={() => onSelect(group)} zIndex={2} />
        )
      })}
    </>
  )
}

export const destinationIcon =
  'data:image/svg+xml;utf8,' +
  encodeURIComponent(
    '<svg xmlns="http://www.w3.org/2000/svg" width="30" height="40" viewBox="0 0 36 48"><path d="M18 0C8 0 0 7.8 0 17.5 0 30.6 18 48 18 48s18-17.4 18-30.5C36 7.8 28 0 18 0Z" fill="#34c759"/><circle cx="18" cy="17" r="6.5" fill="#fff"/></svg>',
  )

/** F6: the selected route in green over gray alternates, and a pin at the destination (numbered circles when there are several stops). */
export function RouteLines({
  routes,
  selectedId,
  stops,
  fit = true,
  onSelect,
}: {
  routes: SafeRoute[]
  selectedId: string | null
  /** The trip's stops in order; the last one is the destination. */
  stops: LatLng[]
  /** Fit the camera to newly planned routes (off while navigating, when the camera follows the student). */
  fit?: boolean
  onSelect: (id: string) => void
}) {
  const map = useMap()
  const firstId = routes[0]?.id

  // Fit the camera to a newly planned route.
  useEffect(() => {
    if (!map || !routes[0] || !fit) return
    const bounds = new google.maps.LatLngBounds()
    routes[0].path.forEach((p) => bounds.extend(p))
    map.fitBounds(bounds, { top: 90, bottom: 400, left: 40, right: 40 })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [map, firstId])

  return (
    <>
      {routes.map((route) => {
        const selected = route.id === selectedId
        return (
          <Polyline
            key={route.id}
            path={route.path}
            strokeColor={selected ? colors.safeGreen : '#8e8e93'}
            strokeOpacity={selected ? 1 : 0.75}
            strokeWeight={selected ? 7 : 5}
            zIndex={selected ? 3 : 1}
            onClick={() => onSelect(route.id)}
          />
        )
      })}
      {stops.map((stop, i) =>
        stops.length === 1 ? (
          <Marker key={i} position={stop} icon={destinationIcon} zIndex={4} />
        ) : (
          <StopMarker key={i} position={stop} number={i + 1} />
        ),
      )}
    </>
  )
}

/** A numbered green circle at a stop, matching its number in the stop list. */
export function StopMarker({ position, number }: { position: LatLng; number: number }) {
  return (
    <Marker
      position={position}
      zIndex={4}
      label={{ text: String(number), color: '#fff', fontSize: '12px', fontWeight: '700' }}
      icon={{ path: google.maps.SymbolPath.CIRCLE, scale: 11, fillColor: colors.safeGreen, fillOpacity: 1, strokeColor: '#fff', strokeWeight: 2.5 }}
    />
  )
}

/** The blue "you are here" dot. */
export function UserDot({ location }: { location: LatLng | null }) {
  if (!location) return null
  return (
    <Marker
      position={location}
      zIndex={5}
      icon={{
        path: google.maps.SymbolPath.CIRCLE,
        scale: 8,
        fillColor: '#0a84ff',
        fillOpacity: 1,
        strokeColor: '#fff',
        strokeWeight: 3,
      }}
    />
  )
}

/**
 * Navigation camera. While following, keeps the camera on the student, pointed along their
 * direction of travel; starting or re-centering snaps to a street-level, tilted view, and later
 * fixes keep the student's own zoom and tilt. When navigation ends, flattens back to north-up.
 */
export function NavigationCamera({
  navigating,
  following,
  location,
  heading,
}: {
  navigating: boolean
  following: boolean
  location: LatLng | null
  heading: number | null
}) {
  const map = useMap()
  const wasNavigating = useRef(false)
  const snapped = useRef(false)

  useEffect(() => {
    if (!map) return
    if (wasNavigating.current && !navigating) map.moveCamera({ tilt: 0, heading: 0, zoom: 16 })
    wasNavigating.current = navigating
    if (!navigating || !following) {
      snapped.current = false
      return
    }
    if (!location) return
    const turn = heading != null ? { heading } : {}
    // Move directly: rapid fixes would keep interrupting panTo's animation.
    if (snapped.current) {
      map.moveCamera({ center: location, ...turn })
    } else {
      snapped.current = true
      map.moveCamera({ center: location, zoom: 18, tilt: 45, ...turn })
    }
  }, [map, navigating, following, location, heading])

  return null
}

/** Pans the map when `token` changes. */
export function FocusOn({ target, token }: { target: LatLng | null; token: number }) {
  const map = useMap()
  useEffect(() => {
    if (map && target && token > 0) map.panTo(target)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [map, token])
  return null
}
