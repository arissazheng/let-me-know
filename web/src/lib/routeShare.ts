import { useRef, useState } from 'react'
import type { LatLng } from './geo'
import { secondsToStops, type SafeRoute, type TravelMode } from './routing'
import type { Destination } from '../components/Sheets'
import { supabase } from './supabase'

/** What a friend with the link sees (public.route_share in 007_route_shares.sql). */
export type SharedStop = { name: string; lat: number; lng: number; eta: string | null; arrived: boolean }
export type SharedTrip = {
  sharer_name: string | null
  mode: TravelMode
  stops: SharedStop[]
  path: [number, number][]
  lat: number | null
  lng: number | null
  eta: string | null
  updated_at: string
  ended: boolean
}

export async function loadSharedTrip(id: string): Promise<SharedTrip | null> {
  const { data, error } = await supabase.rpc('route_share', { share_id: id })
  if (error) throw error
  return (data as SharedTrip[])[0] ?? null
}

/** Each stop with when the student should reach it, from where they are now. */
function encodeStops(route: SafeRoute, stops: Destination[], here: LatLng | null): SharedStop[] {
  const left = here ? secondsToStops(route, here) : null
  let elapsed = 0
  return stops.map((s, i) => {
    elapsed += route.legs[i]?.seconds ?? 0
    const seconds = left ? left[i] : elapsed
    return {
      name: s.name,
      lat: s.location.lat,
      lng: s.location.lng,
      eta: seconds == null ? null : etaIn(seconds),
      arrived: seconds == null,
    }
  })
}
/** Rounded to about a meter, which keeps the row small. */
const encodePath = (path: LatLng[]) => path.map((p) => [Math.round(p.lat * 1e5) / 1e5, Math.round(p.lng * 1e5) / 1e5])
const etaIn = (seconds: number) => new Date(Date.now() + seconds * 1000).toISOString()

/** "Arissa" from the Google account's name, or the start of the email address. */
async function firstName() {
  const { data } = await supabase.auth.getUser()
  const full = data.user?.user_metadata?.full_name as string | undefined
  return full?.split(' ')[0] ?? data.user?.email?.split('@')[0] ?? null
}

/**
 * Shares the student's route and live position with a friend through a link. The friend opens it
 * on the web, with no account.
 */
export function useRouteShare() {
  const [link, setLink] = useState<string | null>(null)
  const state = useRef({
    id: null as string | null,
    link: null as string | null,
    lastSent: 0,
    // The route and stops being shared, to work out the time to each stop as the student moves.
    route: null as SafeRoute | null,
    stops: [] as Destination[],
  })

  /** Starts sharing (or refreshes the route of an existing share) and returns the link to send. */
  async function start(route: SafeRoute, stops: Destination[], location: LatLng | null) {
    if (state.current.link) {
      await updateRoute(route, stops, location)
      return state.current.link
    }
    const id = crypto.randomUUID()
    const encoded = encodeStops(route, stops, location)
    const { error } = await supabase.from('route_shares').insert({
      id,
      sharer_name: await firstName(),
      mode: route.mode,
      stops: encoded,
      path: encodePath(route.path),
      lat: location?.lat ?? null,
      lng: location?.lng ?? null,
      eta: encoded.at(-1)?.eta ?? null,
    })
    if (error) throw error
    const url = `${window.location.origin}/?share=${id}`
    state.current = { id, link: url, lastSent: Date.now(), route, stops }
    setLink(url)
    return url
  }

  /** Sends the student's position and the time to each stop, at most every 5 seconds. */
  async function updateLocation(location: LatLng) {
    const { id, lastSent, route, stops } = state.current
    if (!id || !route || Date.now() - lastSent < 5000) return
    state.current.lastSent = Date.now()
    const encoded = encodeStops(route, stops, location)
    await supabase
      .from('route_shares')
      .update({ stops: encoded, lat: location.lat, lng: location.lng, eta: encoded.at(-1)?.eta ?? null })
      .eq('id', id)
  }

  /** After a re-plan, a change of stops, or a new travel mode, so the friend sees the new route. */
  async function updateRoute(route: SafeRoute, stops: Destination[], location: LatLng | null) {
    const { id } = state.current
    if (!id) return
    state.current.route = route
    state.current.stops = stops
    const encoded = encodeStops(route, stops, location)
    await supabase
      .from('route_shares')
      .update({ mode: route.mode, stops: encoded, path: encodePath(route.path), eta: encoded.at(-1)?.eta ?? null })
      .eq('id', id)
  }

  async function stop() {
    const { id } = state.current
    if (!id) return
    state.current = { id: null, link: null, lastSent: 0, route: null, stops: [] }
    setLink(null)
    await supabase.from('route_shares').update({ ended_at: new Date().toISOString() }).eq('id', id)
  }

  return { link, isSharing: link !== null, start, updateLocation, updateRoute, stop }
}

/** Opens the phone's share sheet (Messages, etc.), or copies the link where there isn't one. Returns what happened. */
export async function sendLink(url: string): Promise<'shared' | 'copied' | 'cancelled'> {
  const text = 'Follow my trip live on Let Me Know:'
  if (navigator.share) {
    try {
      await navigator.share({ text, url })
      return 'shared'
    } catch {
      return 'cancelled'
    }
  }
  await navigator.clipboard.writeText(`${text} ${url}`)
  return 'copied'
}
