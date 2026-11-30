import { Map, Marker, Polyline, useMap } from '@vis.gl/react-google-maps'
import { useEffect, useState } from 'react'
import { BERKELEY, colors, config } from '../lib/config'
import { loadSharedTrip, type SharedTrip } from '../lib/routeShare'
import { destinationIcon, StopMarker } from './MapLayers'

/**
 * What a friend sees when they open a shared route link: the route, the stops, where the student
 * is now and when they'll arrive. No account needed; it refreshes every 5 seconds.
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
  const here = trip?.lat != null && trip.lng != null ? { lat: trip.lat, lng: trip.lng } : null
  const path = trip?.path.map(([lat, lng]) => ({ lat, lng })) ?? []
  const eta = trip?.eta ? new Date(trip.eta).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' }) : null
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
        {path.length > 1 && <Polyline path={path} strokeColor={colors.safeGreen} strokeWeight={6} strokeOpacity={trip?.ended ? 0.4 : 1} />}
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
        <FitOnce points={path.length ? path : here ? [here] : []} />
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
                {name} is walking to {destination?.name ?? 'their destination'}
              </div>
              <div className="shared-sub">
                {eta && <strong>Arrives around {eta}</strong>}
                {eta && ' · '}Updated {updated}
              </div>
              {trip.stops.length > 1 && (
                <div className="shared-sub">Stops: {trip.stops.map((s) => s.name).join(' → ')}</div>
              )}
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
