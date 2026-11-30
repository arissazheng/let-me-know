import { Map, type MapCameraChangedEvent } from '@vis.gl/react-google-maps'
import { useEffect, useRef, useState } from 'react'
import { BERKELEY, config } from '../lib/config'
import { submitReport, useLocation, usePopulation, useReports, type Report } from '../lib/data'
import type { LatLng } from '../lib/geo'
import { useNavigator } from '../lib/navigation'
import { usePref } from '../lib/prefs'
import { passesNear, safeRoutes, type Ride, type SafeRoute, type TravelMode } from '../lib/routing'
import { sendLink, useRouteShare } from '../lib/routeShare'
import { supabase } from '../lib/supabase'
import { Check, Filter, Gear, Locate, Pin, Search, ShareIcon } from './Icons'
import { FocusOn, GlowLayers, NavigationCamera, ReportPins, RouteLines, UserDot } from './MapLayers'
import { NavigationBar, RerouteAlert, RideRatingCard, TurnBanner } from './Navigation'
import { useTransitInfo } from '../lib/transitInfo'
import { RouteCard } from './RouteCard'
import { ActionFab, ReportForm, ReportView } from './ReportCards'
import { useCampus } from '../lib/campus'
import { SettingsSheet } from './Settings'
import { SearchSheet, type Destination } from './Sheets'

/** The home screen: map, live reports, glows, search, safer routes, and reporting. */
export function MapScreen({ email }: { email?: string }) {
  const avoidIncidents = usePref('avoidIncidents', true)
  const avoidPoorLighting = usePref('avoidPoorLighting', true)
  const preferBusierStreets = usePref('preferBusierStreets', true)
  const shareLocation = usePref('shareLocation', false)
  const notifyNewReports = usePref('notifyNewReports', false)
  const [showReports, setShowReports] = usePref('showReports', true)
  const [showLights, setShowLights] = usePref('showLightGlow', true)
  const [showPopulation, setShowPopulation] = usePref('showPopulationGlow', true)

  const campus = useCampus()
  const campusCenter = campus?.lat != null && campus.lng != null ? { lat: campus.lat, lng: campus.lng } : null
  // Without the student's location yet, start the map on their campus.
  useEffect(() => {
    if (campusCenter && !location) focusOn(campusCenter)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [campus?.domain, campus?.status])
  const { reports, latestLive, error: reportsError } = useReports()
  const { cells, crowdLevel } = usePopulation()
  const { location, heading } = useLocation(shareLocation[0])

  const [center, setCenter] = useState<LatLng>(BERKELEY)
  const [focusToken, setFocusToken] = useState(0)
  /** Where the next focus moves the map; null means the student's location. */
  const [focusTarget, setFocusTarget] = useState<LatLng | null>(null)
  const [menuOpen, setMenuOpen] = useState(false)
  /** The reports being read: one, or several that are probably the same incident. */
  const [selectedReports, setSelectedReports] = useState<Report[] | null>(null)
  const setSelectedReport = (report: Report | null) => setSelectedReports(report ? [report] : null)
  const [placing, setPlacing] = useState(false)
  const [reportAt, setReportAt] = useState<LatLng | null>(null)
  const [searching, setSearching] = useState(false)
  const [searchingReportPlace, setSearchingReportPlace] = useState(false)
  const [settingsOpen, setSettingsOpen] = useState(false)

  /** The trip's stops in order; the last one is the destination. */
  const [stops, setStops] = useState<Destination[]>([])
  const destination = stops.at(-1) ?? null
  const [addingStop, setAddingStop] = useState(false)
  const [mode, setMode] = useState<TravelMode>('walk')
  const share = useRouteShare()
  const transitInfo = useTransitInfo()
  /** The bus or train the student is riding now, with a random id for its anonymous pings. */
  const riding = useRef<{ ride: Ride; id: string; since: number; lastPing: number } | null>(null)
  /** Rides already asked about, so the rating card shows once per ride. */
  const askedAboutRides = useRef(new Set<string>())
  const [ratingRide, setRatingRide] = useState<Ride | null>(null)
  const [routes, setRoutes] = useState<SafeRoute[]>([])
  const [selectedRouteId, setSelectedRouteId] = useState<string | null>(null)
  const [routing, setRouting] = useState(false)
  const [routeError, setRouteError] = useState<string | null>(null)
  const [banner, setBanner] = useState<string | null>(null)
  /** The report that last made the route re-plan, shown until the student closes or opens it. */
  const [rerouteReport, setRerouteReport] = useState<Report | null>(null)
  const navigator = useNavigator()
  const nav = navigator.state
  /** During navigation the camera follows the student until they move the map themselves. */
  const [following, setFollowing] = useState(true)

  const prefs = {
    avoidIncidents: avoidIncidents[0],
    avoidPoorLighting: avoidPoorLighting[0],
    preferBusierStreets: preferBusierStreets[0],
  }

  async function planRoute(to: Destination[] = stops, by: TravelMode = mode) {
    if (to.length === 0) return
    if (!location) {
      setRouteError('Turn on location to plan a route.')
      return
    }
    setRouting(true)
    setRouteError(null)
    try {
      const planned = await safeRoutes(location, to.map((s) => s.location), by, reports, crowdLevel, prefs)
      setRoutes(planned)
      setSelectedRouteId(planned[0]?.id ?? null)
      // Mid-walk re-plans (new report or off route) continue guidance on the new route.
      if (nav && planned[0]) navigator.replace(planned[0])
      if (planned[0]) share.updateRoute(planned[0], to, location)
    } catch (e) {
      setRoutes([])
      setRouteError((e as Error).message)
    } finally {
      setRouting(false)
    }
  }

  // Routes self-correct when a new report lands near the route being shown (F8).
  const lastHandled = useRef<string | null>(null)
  useEffect(() => {
    if (!latestLive || latestLive.id === lastHandled.current) return
    lastHandled.current = latestLive.id
    const current = nav?.route ?? routes.find((r) => r.id === selectedRouteId)
    if (!destination || !current || !passesNear(current, latestLive, 75)) return
    const report = latestLive
    planRoute().then(() => setRerouteReport(report))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [latestLive])

  // Turn-by-turn progress on every location fix; re-plan if the student walks off the route.
  useEffect(() => {
    if (!location) return
    if (share.isSharing) share.updateLocation(location)
    trackRide(location)
    if (!nav) return
    if (navigator.update(location)) planRoute().then(() => showBanner('Off route. Found a new safer route.'))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [location])

  /** Moves the map to a place, or to the student's location when null. */
  function focusOn(target: LatLng | null) {
    setFocusTarget(target)
    setFocusToken((t) => t + 1)
  }

  function showBanner(text: string) {
    setBanner(text)
    setTimeout(() => setBanner((current) => (current === text ? null : current)), 5000)
  }

  function startNavigation() {
    const route = routes.find((r) => r.id === selectedRouteId)
    if (!route) return
    setFollowing(true)
    navigator.start(route)
  }

  // Re-plan when route preferences change.
  useEffect(() => {
    if (destination) planRoute()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [prefs.avoidIncidents, prefs.avoidPoorLighting, prefs.preferBusierStreets])

  const selectedRoute = nav?.route ?? routes.find((r) => r.id === selectedRouteId) ?? null

  /**
   * On a bus or train: sends its position anonymously every 15 seconds (when location sharing is
   * on), and after a minute on board offers the optional rating card once.
   */
  function trackRide(here: LatLng) {
    const ride = nav?.route.rides.find((r) => r.maneuverIndex === nav.currentStep)
    if (!ride) {
      riding.current = null
      return
    }
    if (riding.current?.ride.maneuverIndex !== ride.maneuverIndex || riding.current.ride.key !== ride.key)
      riding.current = { ride, id: crypto.randomUUID(), since: Date.now(), lastPing: 0 }
    const current = riding.current
    if (shareLocation[0] && Date.now() - current.lastPing >= 15000) {
      current.lastPing = Date.now()
      transitInfo.ping(ride, current.id, here)
    }
    if (Date.now() - current.since > 60000 && !askedAboutRides.current.has(current.id)) {
      askedAboutRides.current.add(current.id)
      setRatingRide(ride)
    }
  }

  // Tapping a bus or train route shows riders' scores, and live positions while it's picked.
  useEffect(() => {
    const rides = routes.find((r) => r.id === selectedRouteId)?.rides ?? []
    if (nav || rides.length === 0) return
    transitInfo.loadScores(rides)
    const refresh = () => rides.forEach((r) => transitInfo.loadLive(r))
    refresh()
    const timer = setInterval(refresh, 20000)
    return () => clearInterval(timer)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedRouteId, routes, !!nav])

  /** A new destination, an added or removed stop, or a new order: plan the trip again. */
  function changeStops(next: Destination[]) {
    setStops(next)
    planRoute(next)
  }

  /** Starts sharing the route with a friend, then opens the share sheet (Messages, etc.) with the link. */
  async function shareRoute() {
    if (!selectedRoute) return
    try {
      const url = await share.start(selectedRoute, stops, location)
      if ((await sendLink(url)) === 'copied') showBanner('Link copied. Paste it in a text to a friend.')
    } catch (e) {
      setRouteError(`Couldn't share your route: ${(e as Error).message}`)
    }
  }

  function endRoute() {
    navigator.stop()
    share.stop()
    setRerouteReport(null)
    setStops([])
    setRoutes([])
    setSelectedRouteId(null)
    setRouteError(null)
  }

  const message = reportsError ?? routeError

  // Hold the + button and slide to Report, campus police, or 911.
  const fab = (
    <ActionFab
      policeName={campus?.police_phone ? campus.police_name : null}
      onAction={(action) => {
        if (action === 'report') setPlacing(true)
        else window.location.href = action === 'police' ? `tel:${campus?.police_phone}` : 'tel:911'
      }}
    />
  )

  return (
    <div className="map-screen">
      <Map
        className="map"
        defaultCenter={BERKELEY}
        defaultZoom={15.5}
        mapId={config.googleMapId}
        renderingType="VECTOR"
        headingInteractionEnabled
        tiltInteractionEnabled
        disableDefaultUI
        clickableIcons={false}
        gestureHandling="greedy"
        onCameraChanged={(e: MapCameraChangedEvent) => setCenter(e.detail.center)}
        onDragstart={() => nav && setFollowing(false)}
      >
        <GlowLayers cells={cells} showLights={showLights} showPopulation={showPopulation} dimmed={!!nav} />
        {showReports && <ReportPins reports={reports} onSelect={setSelectedReports} />}
        <RouteLines
          routes={nav ? [nav.route] : routes}
          selectedId={nav?.route.id ?? selectedRouteId}
          stops={stops.map((s) => s.location)}
          fit={!nav}
          onSelect={setSelectedRouteId}
        />
        <UserDot location={location} />
        <FocusOn target={focusTarget ?? location ?? campusCenter ?? BERKELEY} token={focusToken} />
        <NavigationCamera navigating={!!nav} following={following} location={location} heading={heading} />
      </Map>

      {placing && <Pin className="center-pin" />}

      <div className="overlay">
        {nav ? (
          <TurnBanner nav={nav} />
        ) : (
          <div className="top-bar">
            <button className="search-pill glass glass-interactive" onClick={() => setSearching(true)}>
              <Search />
              <span className={destination ? '' : 'placeholder'}>{destination?.name ?? 'Where to?'}</span>
            </button>
            <button className="circle glass glass-interactive" onClick={() => setMenuOpen((o) => !o)} aria-label="Map layers">
              <Filter />
            </button>
          </div>
        )}
        {banner && <div className="banner glass">{banner}</div>}
        {ratingRide && (
          <RideRatingCard
            ride={ratingRide}
            onClose={() => setRatingRide(null)}
            onSubmit={async (crowdedness, cleanliness) => {
              await transitInfo.rate(ratingRide, crowdedness, cleanliness)
              setRatingRide(null)
              showBanner(`Thanks for rating ${ratingRide.name}.`)
            }}
          />
        )}
        {rerouteReport && (
          <RerouteAlert
            report={rerouteReport}
            onViewDetails={() => {
              setSelectedReport(rerouteReport)
              setRerouteReport(null)
            }}
            onClose={() => setRerouteReport(null)}
          />
        )}
        {message && <div className="error-pill glass">{message}</div>}
        <div className="spacer" />

        {placing ? (
          <div className="place-panel glass">
            <div>Where did it happen? Drag the map to move the pin, or:</div>
            <div className="place-options">
              <button className="btn-glass glass glass-interactive" disabled={!location} onClick={() => focusOn(null)}>
                <Locate className="icon-sm" /> My Location
              </button>
              <button className="btn-glass glass glass-interactive" onClick={() => setSearchingReportPlace(true)}>
                <Search className="icon-sm" /> Type a Place
              </button>
            </div>
            <div className="row">
              <button className="btn-glass glass glass-interactive" onClick={() => setPlacing(false)}>Cancel</button>
              <button className="btn-prominent red" onClick={() => setReportAt(center)}>Next</button>
            </div>
          </div>
        ) : nav ? (
          <>
          <div className="nav-actions">
            {!following && (
              <button className="btn-glass glass glass-interactive" onClick={() => setFollowing(true)}>
                ▲ Re-center
              </button>
            )}
            <span style={{ flex: 1 }} />
            {share.isSharing ? (
              <>
                <button className="btn-glass glass glass-interactive sharing" onClick={shareRoute}>
                  <ShareIcon className="icon-sm" /> Sharing Live
                </button>
                <button className="btn-glass glass glass-interactive" onClick={() => share.stop()}>Stop</button>
              </>
            ) : (
              <button className="btn-glass glass glass-interactive" onClick={shareRoute}>
                <ShareIcon className="icon-sm" /> Share Live Route
              </button>
            )}
          </div>
          <NavigationBar
            nav={nav}
            muted={navigator.muted}
            onToggleMute={() => navigator.setMuted(!navigator.muted)}
            onReport={() => setPlacing(true)}
            onEnd={endRoute}
          />
          </>
        ) : destination ? (
          // The card stays up while planning and when no route is found, so the stops or mode can be changed.
          // Reporting stays available mid-route; the student is most likely to see something while walking.
          <>
            <div style={{ alignSelf: 'flex-end' }}>{fab}</div>
            <RouteCard
              stops={stops}
              onStopsChange={changeStops}
              mode={mode}
              onModeChange={(next) => {
                setMode(next)
                planRoute(stops, next)
              }}
              routes={routes}
              routing={routing}
              selectedId={selectedRouteId}
              sharing={share.isSharing}
              transitInfo={transitInfo}
              onSelect={setSelectedRouteId}
              onAddStop={() => setAddingStop(true)}
              onShare={shareRoute}
              onStart={startNavigation}
              onClose={endRoute}
            />
          </>
        ) : (
          <>
            {(showLights || showPopulation) && (
              <div className="legend glass">
                {showLights && <span><i style={{ background: '#ffcc00', boxShadow: '0 0 6px #ffcc00' }} />Streetlights</span>}
                {showPopulation && <span><i style={{ background: '#0a84ff', boxShadow: '0 0 6px #0a84ff' }} />Students</span>}
              </div>
            )}
            <div className="bottom-bar">
              <button className="circle glass glass-interactive" onClick={() => setSettingsOpen(true)} aria-label="Settings">
                <Gear />
              </button>
              <div className="bottom-right">
                <button className="circle glass glass-interactive" onClick={() => focusOn(null)} aria-label="My location">
                  <Locate />
                </button>
                {fab}
              </div>
            </div>
          </>
        )}
      </div>

      {menuOpen && (
        <>
          <div style={{ position: 'fixed', inset: 0, zIndex: 4 }} onClick={() => setMenuOpen(false)} />
          <div className="menu glass">
            {[
              ['Reports', showReports, setShowReports],
              ['Streetlights', showLights, setShowLights],
              ['Students', showPopulation, setShowPopulation],
            ].map(([label, on, set]) => (
              <button key={label as string} onClick={() => (set as (v: boolean) => void)(!on)}>
                <span className="check">{on ? <Check className="icon" /> : null}</span>
                {label as string}
              </button>
            ))}
          </div>
        </>
      )}

      {reportAt && (
        <ReportForm
          onClose={() => setReportAt(null)}
          onSubmit={async (report) => {
            await submitReport({ ...report, at: reportAt })
            setPlacing(false)
          }}
        />
      )}
      {searching && (
        <SearchSheet
          near={location ?? center}
          onClose={() => setSearching(false)}
          onPick={(d) => changeStops([d])}
        />
      )}
      {addingStop && (
        <SearchSheet
          title="Add a Stop"
          near={location ?? center}
          onClose={() => setAddingStop(false)}
          onPick={(d) => changeStops([...stops, d])}
        />
      )}
      {searchingReportPlace && (
        <SearchSheet
          title="Where did it happen?"
          near={location ?? center}
          onClose={() => setSearchingReportPlace(false)}
          onPick={(d) => focusOn(d.location)}
        />
      )}
      {settingsOpen && (
        <SettingsSheet
          prefs={{ avoidIncidents, avoidPoorLighting, preferBusierStreets, shareLocation, notifyNewReports }}
          email={email}
          onOpenReport={setSelectedReport}
          onSignOut={() => supabase.auth.signOut()}
          onClose={() => setSettingsOpen(false)}
        />
      )}
      {/* Last, so a report opened from the Incident Tracker shows above Settings. */}
      {selectedReports && <ReportView reports={selectedReports} onClose={() => setSelectedReports(null)} />}
    </div>
  )
}
