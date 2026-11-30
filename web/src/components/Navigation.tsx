import { useState } from 'react'
import type { Report } from '../lib/data'
import type { Ride } from '../lib/routing'
import type { NavigationState } from '../lib/navigation'
import { turnAngle } from '../lib/routing'
import { formatDistance } from './RouteCard'
import { Close, ReportBubble } from './Icons'

/** Top banner during navigation: the next turn and how far away it is. */
export function TurnBanner({ nav }: { nav: NavigationState }) {
  const angle = nav.nextManeuver ? turnAngle(nav.nextManeuver.type) : 0
  return (
    <div className="turn-banner glass">
      <div className="turn-icon">
        {nav.hasArrived || angle === null ? (
          <svg viewBox="0 0 24 24" width="36" height="36" fill="currentColor">
            <path d="M12 2a7 7 0 0 0-7 7c0 5.2 7 13 7 13s7-7.8 7-13a7 7 0 0 0-7-7Zm0 9.5A2.5 2.5 0 1 1 12 6.5a2.5 2.5 0 0 1 0 5Z" />
          </svg>
        ) : (
          <svg viewBox="0 0 24 24" width="36" height="36" fill="none" stroke="currentColor" strokeWidth="2.6" strokeLinecap="round" strokeLinejoin="round" style={{ transform: `rotate(${angle}deg)` }}>
            <path d="M12 20V5M6 11l6-6 6 6" />
          </svg>
        )}
      </div>
      <div style={{ minWidth: 0 }}>
        {nav.hasArrived ? (
          <div className="turn-distance">You've arrived</div>
        ) : (
          <>
            <div className="turn-distance">{formatDistance(nav.metersToManeuver)}</div>
            <div className="turn-text">{nav.nextManeuver?.instruction ?? 'Continue'}</div>
          </>
        )}
      </div>
    </div>
  )
}

/** Bottom bar during navigation: time and distance left, arrival time, report, mute, and end. */
export function NavigationBar({
  nav,
  muted,
  onToggleMute,
  onReport,
  onEnd,
}: {
  nav: NavigationState
  muted: boolean
  onToggleMute: () => void
  onReport: () => void
  onEnd: () => void
}) {
  const arrival = new Date(Date.now() + nav.remainingSeconds * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
  return (
    <div className="nav-bar glass">
      <button className="circle report-circle" onClick={onReport} aria-label="Report">
        <ReportBubble />
      </button>
      <div className="nav-eta">
        <div className="mins">{Math.max(Math.round(nav.remainingSeconds / 60), 1)} min</div>
        <div className="sub">
          {formatDistance(nav.remainingMeters)} · {arrival}
        </div>
      </div>
      <button className="circle glass glass-interactive" onClick={onToggleMute} aria-label={muted ? 'Unmute' : 'Mute'}>
        <svg viewBox="0 0 24 24" className="icon" fill="currentColor">
          <path d="M4 9v6h4l5 4V5L8 9H4Z" />
          {muted ? (
            <path d="m16 9 5 6m0-6-5 6" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />
          ) : (
            <path d="M16 8.5a5 5 0 0 1 0 7M18.5 6a8.5 8.5 0 0 1 0 12" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />
          )}
        </svg>
      </button>
      <button className="circle glass glass-interactive" onClick={onEnd} aria-label="End">
        <Close />
      </button>
    </div>
  )
}

/** Shown when a new report near the route made it re-plan: what happened, where, and a way to read it. */
export function RerouteAlert({ report, onViewDetails, onClose }: { report: Report; onViewDetails: () => void; onClose: () => void }) {
  return (
    <div className="reroute-alert glass">
      <svg viewBox="0 0 24 24" width="26" height="26" fill="#ff9500" aria-hidden>
        <path d="M10.3 3.6a2 2 0 0 1 3.4 0l8.2 14.2a2 2 0 0 1-1.7 3H3.8a2 2 0 0 1-1.7-3Z" />
        <path d="M12 9v4.5M12 17h.01" stroke="#fff" strokeWidth="2.2" strokeLinecap="round" />
      </svg>
      <div className="reroute-text">
        <div className="reroute-title">Rerouted</div>
        <div>{report.place_name ? `Incident on ${report.place_name}` : 'Incident near your route'}</div>
        <button className="link-button" onClick={onViewDetails}>View Details</button>
      </div>
      <button className="circle-sm glass glass-interactive" onClick={onClose} aria-label="Close">
        <Close />
      </button>
    </div>
  )
}

/**
 * Optional, while riding a bus or train: how crowded and how clean it is, out of 5. Others see
 * each line's averages when choosing a route.
 */
export function RideRatingCard({ ride, onSubmit, onClose }: { ride: Ride; onSubmit: (crowdedness: number, cleanliness: number) => Promise<void>; onClose: () => void }) {
  const [crowdedness, setCrowdedness] = useState(0)
  const [cleanliness, setCleanliness] = useState(0)
  const [sending, setSending] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const stars = (title: string, low: string, high: string, value: number, set: (n: number) => void) => (
    <div className="rating-row">
      <div className="rating-head">
        <strong>{title}</strong>
        <small>1 {low} · 5 {high}</small>
      </div>
      <div className="rating-stars" role="radiogroup" aria-label={title}>
        {[1, 2, 3, 4, 5].map((n) => (
          <button key={n} role="radio" aria-checked={n === value} aria-label={`${title} ${n} of 5`} className={n <= value ? 'on' : ''} onClick={() => set(n)}>
            ★
          </button>
        ))}
      </div>
    </div>
  )
  return (
    <div className="rating-card glass">
      <div className="rating-top">
        <div>
          <div className="reroute-title">How's {ride.name}?</div>
          <small>Optional. Others see the averages when picking a route.</small>
        </div>
        <button className="circle-sm glass glass-interactive" onClick={onClose} aria-label="Close">
          <Close />
        </button>
      </div>
      {stars('Crowdedness', 'Empty', 'Packed', crowdedness, setCrowdedness)}
      {stars('Cleanliness', 'Dirty', 'Spotless', cleanliness, setCleanliness)}
      {error && <div className="group-footer destructive">{error}</div>}
      <button
        className="btn-prominent"
        disabled={!crowdedness || !cleanliness || sending}
        onClick={async () => {
          setSending(true)
          try {
            await onSubmit(crowdedness, cleanliness)
          } catch (e) {
            setError(`Couldn't send your rating: ${(e as Error).message}`)
          } finally {
            setSending(false)
          }
        }}
      >
        {sending ? 'Sending…' : 'Submit'}
      </button>
    </div>
  )
}
