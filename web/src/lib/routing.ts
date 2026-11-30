import { config } from './config'
import type { Report } from './data'
import { decodePolyline, decodePolyline6, densify, distance, type LatLng } from './geo'
import { hasStreetlights, isLit } from './streetlights'

/** Settings-page preferences (F7). */
export type RoutePreferences = {
  avoidIncidents: boolean
  avoidPoorLighting: boolean
  preferBusierStreets: boolean
}

/**
 * How the student is getting there. Walking, biking, and driving are routed by Valhalla;
 * bus and train by Google's Routes API, which has transit schedules.
 */
export type TravelMode = 'walk' | 'bike' | 'car' | 'bus' | 'train'
export const TRAVEL_MODES: { mode: TravelMode; title: string; verb: string }[] = [
  { mode: 'walk', title: 'Walk', verb: 'walking' },
  { mode: 'bike', title: 'Bike / Scooter', verb: 'biking' },
  { mode: 'car', title: 'Car', verb: 'driving' },
  { mode: 'bus', title: 'Bus', verb: 'taking the bus' },
  { mode: 'train', title: 'Train', verb: 'taking the train' },
]
const COSTING: Partial<Record<TravelMode, string>> = { walk: 'pedestrian', bike: 'bicycle', car: 'auto' }
/** Streetlights and crowds only matter for routes the student is out on the street for. */
export const scoresStreets = (mode: TravelMode) => mode === 'walk' || mode === 'bike'

/** One bus or train taken on a route. */
export type Ride = {
  /** Vehicle type and line, e.g. "BUS:51B": what ratings and live positions are grouped by. */
  key: string
  /** "Bus 51B" */
  name: string
  headsign: string | null
  /** Where the student gets on. */
  stopName: string
  stop: LatLng | null
  /** Index of this ride's step in the route's maneuvers. */
  maneuverIndex: number
}

/** The part of a route that ends at one stop. */
export type RouteLeg = { endIndex: number; seconds: number }

/** A route scored for safety (F6). */
export type SafeRoute = {
  id: string
  mode: TravelMode
  path: LatLng[]
  meters: number
  seconds: number
  /** Share of the route within ~35 m of a city streetlight. */
  litFraction: number
  /** 0 (empty) … 1 (busy), from population pings. */
  crowdLevel: number
  /** Live reports within 50 m of the route. */
  nearbyReports: number
  score: number
  /** Turn-by-turn steps, in order. */
  maneuvers: Maneuver[]
  /** One leg per stop, so the time to each stop is known. */
  legs: RouteLeg[]
  /** For bus and train: the first ride, e.g. "Bus 51B · leaves 6:45 PM from Telegraph & Durant". */
  summary: string | null
  /** For bus and train: each bus or train taken, in order. */
  rides: Ride[]
}

/** One turn-by-turn step from Valhalla. */
export type Maneuver = {
  /** Valhalla maneuver type (e.g. 10 = right, 15 = left, 4–6 = arrive); 100 = board a bus, 101 = board a train. */
  type: number
  instruction: string
  /** Index into the route path where this step begins. */
  beginIndex: number
}

/** Arrow rotation in degrees for a maneuver type (null = destination pin). */
export function turnAngle(type: number): number | null {
  if ((type >= 4 && type <= 6) || type >= 100) return null
  if ([9, 20, 23].includes(type)) return 45
  if (type === 10) return 90
  if (type === 11) return 135
  if (type === 12 || type === 13) return 180
  if (type === 14) return -135
  if (type === 15) return -90
  if ([16, 21, 24].includes(type)) return -45
  return 0
}

/** Whether `point` lies within `meters` of `route`. */
export function passesNear(route: SafeRoute, point: LatLng, meters: number) {
  return densify(route.path).some((p) => distance(p, point) <= meters)
}

/**
 * Routes from `origin` through each of `stops` in order (the last is the destination) that avoid
 * live incidents and, on foot or by bike, prefer lit streets, then ranks the alternatives by
 * lighting, crowds, and nearby reports.
 */
export async function safeRoutes(
  origin: LatLng,
  stops: LatLng[],
  mode: TravelMode,
  reports: Report[],
  crowdLevel: (p: LatLng) => number,
  prefs: RoutePreferences,
): Promise<SafeRoute[]> {
  const points = [origin, ...stops]
  const costing = COSTING[mode]
  let trips: Trip[]
  if (costing) {
    // Valhalla can't exclude an area that contains the start, a stop, or the end, so skip those reports.
    const avoidable = prefs.avoidIncidents ? reports.filter((r) => points.every((p) => distance(r, p) > 60)) : []
    const preferLit = prefs.avoidPoorLighting && mode === 'walk'
    try {
      trips = await request(points, costing, mode, avoidable, preferLit)
    } catch (error) {
      // If avoiding every incident leaves no path, fall back to scoring unrestricted routes.
      if (avoidable.length === 0) throw error
      trips = await request(points, costing, mode, [], preferLit)
    }
  } else {
    trips = await transitRoutes(points, mode)
  }

  const streets = scoresStreets(mode)
  return trips
    .map((trip) => {
      const samples = densify(trip.path)
      const lit = streets && samples.length ? samples.filter((p) => isLit(p)).length / samples.length : 0
      const crowd = streets && samples.length ? samples.reduce((sum, p) => sum + crowdLevel(p), 0) / samples.length : 0
      const nearby = reports.filter((r) => samples.some((p) => distance(p, r) <= 50)).length

      let score = trip.seconds / 60
      if (prefs.avoidIncidents) score += nearby * 100
      if (streets && prefs.avoidPoorLighting && hasStreetlights()) score += (1 - lit) * 50
      if (streets && prefs.preferBusierStreets) score += (1 - crowd) * 30

      return {
        id: crypto.randomUUID(),
        mode,
        legs: trip.legs,
        summary: trip.summary ?? null,
        rides: trip.rides ?? [],
        path: trip.path,
        meters: trip.meters,
        seconds: trip.seconds,
        litFraction: lit,
        crowdLevel: crowd,
        nearbyReports: nearby,
        score,
        maneuvers: trip.maneuvers,
      }
    })
    .sort((a, b) => a.score - b.score)
}

/** Seconds from `here` to each stop, or null for stops already passed. */
export function secondsToStops(route: SafeRoute, here: LatLng): (number | null)[] {
  const { path, legs } = route
  if (path.length < 2) return legs.map(() => null)
  const cumulative = [0]
  for (let i = 1; i < path.length; i++) cumulative.push(cumulative[i - 1] + distance(path[i - 1], path[i]))
  const along = distanceAlong(path, cumulative, here)
  // Time at a distance along the route, from each leg's own pace.
  const timeAt = (d: number) => {
    let elapsed = 0
    let start = 0
    for (const leg of legs) {
      const end = cumulative[Math.min(leg.endIndex, cumulative.length - 1)]
      if (d <= end) return elapsed + (end > start ? (d - start) / (end - start) : 0) * leg.seconds
      elapsed += leg.seconds
      start = end
    }
    return elapsed
  }
  const now = timeAt(along)
  let elapsed = 0
  return legs.map((leg) => {
    elapsed += leg.seconds
    const end = cumulative[Math.min(leg.endIndex, cumulative.length - 1)]
    return along >= end - 20 ? null : Math.max(elapsed - now, 0)
  })
}

/** Distance along `path` to the point on it nearest `point`. */
function distanceAlong(path: LatLng[], cumulative: number[], point: LatLng) {
  const mLat = 111_320
  const mLng = 111_320 * Math.cos((point.lat * Math.PI) / 180)
  let best = { along: 0, off: Infinity }
  for (let i = 0; i < path.length - 1; i++) {
    const ax = (path[i].lng - point.lng) * mLng
    const ay = (path[i].lat - point.lat) * mLat
    const dx = (path[i + 1].lng - point.lng) * mLng - ax
    const dy = (path[i + 1].lat - point.lat) * mLat - ay
    const lengthSquared = dx * dx + dy * dy
    const t = lengthSquared > 0 ? Math.min(Math.max(-(ax * dx + ay * dy) / lengthSquared, 0), 1) : 0
    const off = Math.hypot(ax + t * dx, ay + t * dy)
    if (off < best.off) best = { along: cumulative[i] + t * (cumulative[i + 1] - cumulative[i]), off }
  }
  return best.along
}

/** A route before it is scored: where it goes, how long it takes, and its steps. */
type Trip = { path: LatLng[]; meters: number; seconds: number; maneuvers: Maneuver[]; legs: RouteLeg[]; summary?: string | null; rides?: Ride[] }

function noRoute(mode: TravelMode, message = '') {
  const kind = { walk: 'walking', bike: 'biking', car: 'driving', bus: 'bus', train: 'train' }[mode]
  return new Error(`No ${kind} route found. ${message}`.trim())
}

type ValhallaTrip = {
  summary: { length: number; time: number }
  legs: { shape: string; summary?: { time: number }; maneuvers?: { type: number; instruction: string; begin_shape_index: number }[] }[]
}

async function request(points: LatLng[], costing: string, mode: TravelMode, avoid: Report[], preferLit: boolean): Promise<Trip[]> {
  const response = await fetch(`${config.valhallaUrl}/route`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      // "break": the student stops at every stop, and each one is announced on arrival.
      locations: points.map((p) => ({ lat: p.lat, lon: p.lng, type: 'break' })),
      costing,
      ...(costing === 'pedestrian' ? { costing_options: { pedestrian: { use_lit: preferLit ? 1 : 0 } } } : {}),
      exclude_polygons: avoid.map((r) => square(r, 40)),
      // Valhalla only offers alternatives for routes without stops along the way.
      alternates: points.length === 2 ? 2 : 0,
      units: 'kilometers',
    }),
  })
  const json = (await response.json()) as { trip?: ValhallaTrip; alternates?: { trip: ValhallaTrip }[]; error?: string }
  if (!json.trip) throw noRoute(mode, json.error)
  return [json.trip, ...(json.alternates ?? []).map((a) => a.trip)].map((trip) => {
    // One leg per stop. Each leg's maneuvers index into that leg's shape, so shift them by
    // where the leg starts in the joined path.
    const path: LatLng[] = []
    const maneuvers: Maneuver[] = []
    const legs: RouteLeg[] = []
    for (const leg of trip.legs) {
      const offset = path.length
      path.push(...decodePolyline6(leg.shape))
      for (const m of leg.maneuvers ?? [])
        maneuvers.push({ type: m.type, instruction: m.instruction, beginIndex: Math.min(offset + m.begin_shape_index, Math.max(path.length - 1, 0)) })
      legs.push({ endIndex: Math.max(path.length - 1, 0), seconds: leg.summary?.time ?? 0 })
    }
    return { path, meters: trip.summary.length * 1000, seconds: trip.summary.time, maneuvers, legs }
  })
}

/** Closed lon/lat ring, as Valhalla's exclude_polygons expects. */
function square(c: LatLng, halfSide: number): number[][] {
  const dLat = halfSide / 111_320
  const dLng = halfSide / (111_320 * Math.cos((c.lat * Math.PI) / 180))
  return [
    [c.lng - dLng, c.lat - dLat],
    [c.lng + dLng, c.lat - dLat],
    [c.lng + dLng, c.lat + dLat],
    [c.lng - dLng, c.lat + dLat],
    [c.lng - dLng, c.lat - dLat],
  ]
}

// --- Bus and train (Google Routes API) --------------------------------------

type GoogleStep = {
  polyline?: { encodedPolyline?: string }
  navigationInstruction?: { maneuver?: string; instructions?: string }
  transitDetails?: {
    stopDetails?: {
      departureStop?: { name?: string; location?: { latLng?: { latitude?: number; longitude?: number } } }
      arrivalStop?: { name?: string }
      departureTime?: string
    }
    transitLine?: { name?: string; nameShort?: string; vehicle?: { type?: string; name?: { text?: string } } }
    headsign?: string
    stopCount?: number
  }
}
type GoogleRoute = { duration?: string; distanceMeters?: number; legs?: { duration?: string; steps?: GoogleStep[] }[] }

/**
 * Bus and train routes from Google's Routes API, which knows the schedules. Uses the same Google
 * key as the map; the Routes API must be enabled on it. Transit can't take stops along the way,
 * so each stop is its own request and the pieces are joined.
 */
async function transitRoutes(points: LatLng[], mode: TravelMode): Promise<Trip[]> {
  if (points.length === 2) return transitRequest(points[0], points[1], mode, true, new Date())
  let joined: Trip | null = null
  let departure = new Date()
  for (let i = 0; i < points.length - 1; i++) {
    const [piece] = await transitRequest(points[i], points[i + 1], mode, false, departure)
    if (!piece) throw noRoute(mode)
    departure = new Date(departure.getTime() + piece.seconds * 1000)
    if (!joined) joined = piece
    else {
      const offset: number = joined.path.length
      joined = {
        path: [...joined.path, ...piece.path],
        meters: joined.meters + piece.meters,
        seconds: joined.seconds + piece.seconds,
        maneuvers: [...joined.maneuvers, ...piece.maneuvers.map((m) => ({ ...m, beginIndex: m.beginIndex + offset }))],
        legs: [...joined.legs, ...piece.legs.map((l) => ({ ...l, endIndex: l.endIndex + offset }))],
        summary: joined.summary ?? piece.summary,
        rides: [...(joined.rides ?? []), ...(piece.rides ?? []).map((r) => ({ ...r, maneuverIndex: r.maneuverIndex + joined!.maneuvers.length }))],
      }
    }
  }
  return joined ? [joined] : []
}

async function transitRequest(from: LatLng, to: LatLng, mode: TravelMode, alternatives: boolean, departure: Date): Promise<Trip[]> {
  const response = await fetch('https://routes.googleapis.com/directions/v2:computeRoutes', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'X-Goog-Api-Key': config.googleMapsApiKey,
      'X-Goog-FieldMask': 'routes.duration,routes.distanceMeters,routes.legs.duration,routes.legs.steps',
    },
    body: JSON.stringify({
      origin: { location: { latLng: { latitude: from.lat, longitude: from.lng } } },
      destination: { location: { latLng: { latitude: to.lat, longitude: to.lng } } },
      travelMode: 'TRANSIT',
      departureTime: departure.toISOString(),
      computeAlternativeRoutes: alternatives,
      transitPreferences: { allowedTravelModes: mode === 'bus' ? ['BUS'] : ['TRAIN', 'SUBWAY', 'LIGHT_RAIL', 'RAIL'] },
    }),
  })
  const json = (await response.json()) as { routes?: GoogleRoute[]; error?: { message?: string } }
  if (json.error) throw noRoute(mode, json.error.message)
  const trips = (json.routes ?? []).map((r) => parseTransit(r, mode)).filter((t): t is Trip => t !== null)
  if (trips.length === 0) throw noRoute(mode)
  return trips
}

const seconds = (duration?: string) => Number.parseFloat(duration ?? '0') || 0

function parseTransit(route: GoogleRoute, mode: TravelMode): Trip | null {
  const path: LatLng[] = []
  const maneuvers: Maneuver[] = []
  const legs: RouteLeg[] = []
  const rides: Ride[] = []
  let summary: string | null = null
  for (const leg of route.legs ?? []) {
    for (const step of leg.steps ?? []) {
      const begin = path.length
      path.push(...decodePolyline(step.polyline?.encodedPolyline ?? '', 1e5))
      const t = step.transitDetails
      if (t) {
        const vehicle = t.transitLine?.vehicle?.name?.text ?? 'Transit'
        const line = [vehicle, t.transitLine?.nameShort ?? t.transitLine?.name].filter(Boolean).join(' ')
        const from = t.stopDetails?.departureStop?.name ?? 'the stop'
        const time = t.stopDetails?.departureTime
          ? new Date(t.stopDetails.departureTime).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
          : null
        let instruction = `Take ${line}${t.headsign ? ` toward ${t.headsign}` : ''} at ${from}${time ? ` (${time})` : ''}`
        if (t.stopDetails?.arrivalStop?.name)
          instruction += `. Get off at ${t.stopDetails.arrivalStop.name}${t.stopCount ? `, ${t.stopCount} stop${t.stopCount === 1 ? '' : 's'}` : ''}`
        summary ??= [line, time ? `leaves ${time} from ${from}` : null].filter(Boolean).join(' · ')
        const ll = t.stopDetails?.departureStop?.location?.latLng
        rides.push({
          key: `${t.transitLine?.vehicle?.type ?? 'TRANSIT'}:${t.transitLine?.nameShort ?? t.transitLine?.name ?? ''}`,
          name: line,
          headsign: t.headsign ?? null,
          stopName: from,
          stop: ll?.latitude != null && ll.longitude != null ? { lat: ll.latitude, lng: ll.longitude } : null,
          maneuverIndex: maneuvers.length,
        })
        maneuvers.push({ type: t.transitLine?.vehicle?.type === 'BUS' ? 100 : 101, instruction: `${instruction}.`, beginIndex: begin })
      } else if (step.navigationInstruction?.instructions) {
        maneuvers.push({ type: googleTurn(step.navigationInstruction.maneuver), instruction: step.navigationInstruction.instructions, beginIndex: begin })
      }
    }
    legs.push({ endIndex: Math.max(path.length - 1, 0), seconds: seconds(leg.duration) })
  }
  if (path.length < 2) return null
  maneuvers.push({ type: 4, instruction: 'You have arrived.', beginIndex: path.length - 1 })
  // Google answers with a walk when that beats waiting for a ride.
  summary ??= `Walking is quicker than ${mode === 'bus' ? 'the bus' : 'the train'} here`
  return { path, meters: route.distanceMeters ?? 0, seconds: seconds(route.duration), maneuvers, legs, summary, rides }
}

/** Google's maneuver names as the Valhalla types the turn arrows use. */
function googleTurn(maneuver?: string) {
  switch (maneuver) {
    case 'TURN_RIGHT': return 10
    case 'TURN_SHARP_RIGHT': return 11
    case 'TURN_SLIGHT_RIGHT': case 'RAMP_RIGHT': case 'FORK_RIGHT': return 9
    case 'TURN_LEFT': return 15
    case 'TURN_SHARP_LEFT': return 14
    case 'TURN_SLIGHT_LEFT': case 'RAMP_LEFT': case 'FORK_LEFT': return 16
    case 'UTURN_LEFT': case 'UTURN_RIGHT': return 12
    default: return 8
  }
}
