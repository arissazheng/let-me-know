import { useCallback, useState } from 'react'
import { distance, type LatLng } from './geo'
import type { Ride } from './routing'
import { supabase } from './supabase'

/** A line's average rider scores (008_modes_and_streetlights.sql: transit_line_scores). */
export type LineScores = {
  line_key: string
  /** 1 (empty) … 5 (packed) */
  crowdedness: number
  /** 1 (dirty) … 5 (spotless) */
  cleanliness: number
  ratings: number
}

const rideKey = (ride: Ride) => `${ride.key}|${ride.headsign ?? ''}|${ride.maneuverIndex}`

/** What students say about bus and train lines, and where riders' buses are right now. */
export function useTransitInfo() {
  const [scores, setScores] = useState<Record<string, LineScores>>({})
  const [live, setLive] = useState<Record<string, number | null>>({})

  const loadScores = useCallback(async (rides: Ride[]) => {
    const keys = [...new Set(rides.map((r) => r.key))]
    if (!keys.length) return
    const { data } = await supabase.rpc('transit_line_scores', { keys })
    if (data) setScores((s) => ({ ...s, ...Object.fromEntries((data as LineScores[]).map((row) => [row.line_key, row])) }))
  }, [])

  /** Estimates when the next rider-reported vehicle on this line reaches the ride's stop. */
  const loadLive = useCallback(async (ride: Ride) => {
    if (!ride.stop) return
    const stop = ride.stop
    const { data } = await supabase.rpc('live_vehicles', { key: ride.key, toward: ride.headsign })
    const trails = new Map<string, { at: LatLng; time: number }[]>()
    for (const p of (data ?? []) as { ride_id: string; lat: number; lng: number; created_at: string }[]) {
      const trail = trails.get(p.ride_id) ?? []
      trail.push({ at: { lat: p.lat, lng: p.lng }, time: new Date(p.created_at).getTime() })
      trails.set(p.ride_id, trail)
    }
    let best: number | null = null
    for (const trail of trails.values()) {
      const last = trail[trail.length - 1]
      const meters = distance(last.at, stop)
      // Moving toward the stop, at the speed it has been going (or a typical bus speed).
      let speed = 5
      if (trail.length > 1) {
        const previous = trail[trail.length - 2]
        const closer = distance(previous.at, stop) - meters
        const seconds = (last.time - previous.time) / 1000
        if (closer < -30) continue // heading away: already past this stop
        if (seconds > 0 && closer > 0) speed = Math.min(Math.max(closer / seconds, 2), 15)
      }
      if (meters > 8000) continue
      const eta = Math.max((meters * 1.3) / speed - (Date.now() - last.time) / 1000, 0)
      best = best === null ? eta : Math.min(best, eta)
    }
    setLive((l) => ({ ...l, [rideKey(ride)]: best }))
  }, [])

  const rate = useCallback(async (ride: Ride, crowdedness: number, cleanliness: number) => {
    const { error } = await supabase.from('transit_ratings').insert({ line_key: ride.key, line_name: ride.name, crowdedness, cleanliness })
    if (error) throw error
    setScores(({ [ride.key]: _, ...rest }) => rest)
  }, [])

  /** Where a rider's bus or train is, sent anonymously with a random id for this ride. */
  const ping = useCallback(async (ride: Ride, rideId: string, at: LatLng) => {
    await supabase.from('transit_pings').insert({ ride_id: rideId, line_key: ride.key, headsign: ride.headsign, lat: at.lat, lng: at.lng })
  }, [])

  return {
    scores,
    liveSeconds: (ride: Ride) => live[rideKey(ride)] ?? null,
    loadScores,
    loadLive,
    rate,
    ping,
  }
}

export type TransitInfo = ReturnType<typeof useTransitInfo>
