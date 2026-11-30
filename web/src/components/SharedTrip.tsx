import { Map, Marker, Polyline, useMap } from '@vis.gl/react-google-maps'
import { useEffect, useState } from 'react'
import { BERKELEY, colors, config } from '../lib/config'
import { distance } from '../lib/geo'
import { loadSharedTrip, type SharedTrip } from '../lib/routeShare'
import { TRAVEL_MODES } from '../lib/routing'
import { destinationIcon, StopMarker } from './MapLayers'

/**
 * What a friend sees when they open a shared route link: the student's progress. Where they are
 * now, how long until they reach each stop, and the part of the route still ahead. No account
 * needed; it refreshes every 5 seconds.
 */
export function SharedTripPage({ id }: { id: string }) {
  const [trip, setTrip] = useState<SharedTrip | null | undefined>(undefined)
  const [now, setNow] = useState(Date.now())

  useEffect(() => {
    let stopped = false
    async function refresh() {
      try {
        const next = await loadSharedTrip(id)
        if (!stopped) setTrip(next)
      } catch {
        // Keep showing the last position; the next refresh may work.
      }
      setNow(Date.now())
    }
    refresh()
    const timer = setInterval(refresh, 5000)
    return () => {
      stopped = true
      clearInterval(timer)
    }
  }, [id])

  const name = trip?.sharer_name ?? 'Your friend'
  const destination = trip?.stops.at(-1)
  const verb = TRAVEL_MODES.find((m) => m.mode === trip?.mode)?.verb ?? 'on the way'
  const here = trip?.lat != null && trip.lng != null ? { lat: trip.lat, lng: trip.lng } : null
  const fullPath = trip?.path.map(([lat, lng]) => ({ lat, lng })) ?? []
  // Only the part still ahead: from the point on the route nearest where the student is now.
  const nearest = here ? fullPath.reduce((best, p, i) => (distance(p, here) < distance(fullPath[best], here) ? i : best), 0) : 0
  const path = here ? [here, ...fullPath.slice(nearest + 1)] : fullPath
  const secondsAgo = trip ? Math.max(0, Math.round((now - new Date(trip.updated_at).getTime()) / 1000)) : 0
  const updated = secondsAgo < 60 ? 'just now' : `${Math.round(secondsAgo / 60)} min ago`

  return (
    <div className="map-screen">
      <Map
        className="map"
        defaultCenter={here ?? BERKELEY}
        defaultZoom={15}
        mapId={config.googleMapId}
        disableDefaultUI
        clickableIcons={false}
        gestureHandling="greedy"
      >
        {path.length > 1 && !trip?.ended && <Polyline path={path} strokeColor={colors.safeGreen} strokeWeight={6} />}
        {trip?.stops.map((stop, i) =>
          trip.stops.length === 1 ? (
            <Marker key={i} position={stop} icon={destinationIcon} zIndex={4} />
          ) : (
            <StopMarker key={i} position={stop} number={i + 1} />
          ),
        )}
        {here && (
          <Marker
            position={here}
            zIndex={5}
            icon={{ path: google.maps.SymbolPath.CIRCLE, scale: 9, fillColor: '#0a84ff', fillOpacity: 1, strokeColor: '#fff', strokeWeight: 3 }}
          />
        )}
        <FitOnce points={fullPath.length ? fullPath : here ? [here] : []} />
      </Map>

      <div className="overlay">
        <div className="shared-card glass" role="status">
          {trip === undefined ? (
            <div className="shared-title">Loading…</div>
          ) : trip === null ? (
            <>
              <div className="shared-title">This link has expired</div>
              <div className="shared-sub">Shared routes stop working a day after they're sent.</div>
            </>
          ) : trip.ended ? (
            <>
              <div className="shared-title">{name} is no longer sharing</div>
              <div className="shared-sub">{destination ? `The route to ${destination.name} has ended.` : 'The route has ended.'}</div>
            </>
          ) : (
            <>
              <div className="shared-title">
                {name} is {verb} to {destination?.name ?? 'their destination'}
              </div>
              <div className="shared-sub">Location updated {updated}</div>
              <ol className="shared-stops">
                {trip.stops.map((stop, i) => (
                  <li key={i} className={stop.arrived ? 'arrived' : ''}>
                    <span className="stop-badge">{stop.arrived ? '✓' : i + 1}</span>
                    <span className="stop-name">{stop.name}</span>
                    <span className="shared-eta">{stopTime(stop.eta, stop.arrived, now)}</span>
                  </li>
                ))}
              </ol>
            </>
          )}
        </div>
        <div className="spacer" />
        <a className="shared-footer glass" href="/">
          Shared with Let Me Know, a campus safety app
        </a>
      </div>
    </div>
  )
}

/** "12 min · 6:45 PM", "Arriving", or "Arrived". */
function stopTime(eta: string | null, arrived: boolean, now: number) {
  if (arrived) return 'Arrived'
  if (!eta) return ''
  const at = new Date(eta)
  const minutes = Math.round((at.getTime() - now) / 60000)
  const clock = at.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
  return minutes <= 0 ? 'Arriving' : `${minutes} min · ${clock}`
}

/** Fits the camera to the route the first time it loads. */
function FitOnce({ points }: { points: { lat: number; lng: number }[] }) {
  const map = useMap()
  const [done, setDone] = useState(false)
  useEffect(() => {
    if (!map || done || points.length === 0) return
    if (points.length === 1) map.setCenter(points[0])
    else {
      const bounds = new google.maps.LatLngBounds()
      points.forEach((p) => bounds.extend(p))
      map.fitBounds(bounds, { top: 150, bottom: 80, left: 40, right: 40 })
    }
    setDone(true)
  }, [map, done, points])
  return null
}
