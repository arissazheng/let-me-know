import { useRef, useState } from 'react'
import type { SafeRoute } from '../lib/routing'
import { Bulb, Close, Locate, People, ShareIcon, Warning } from './Icons'
import type { Destination } from './Sheets'

function crowdLabel(level: number) {
  if (level < 0.15) return 'Quiet'
  if (level < 0.45) return 'Some people'
  return 'Busy'
}

export function formatDistance(meters: number) {
  const miles = meters / 1609.34
  return miles < 0.1 ? `${Math.round(meters * 3.281)} ft` : `${miles.toFixed(1)} mi`
}

/** F6: the stops on the trip, the suggested routes and what makes each one safer. */
export function RouteCard({
  stops,
  onStopsChange,
  routes,
  selectedId,
  sharing,
  onSelect,
  onAddStop,
  onShare,
  onStart,
  onClose,
}: {
  stops: Destination[]
  onStopsChange: (stops: Destination[]) => void
  routes: SafeRoute[]
  selectedId: string | null
  sharing: boolean
  onSelect: (id: string) => void
  onAddStop: () => void
  onShare: () => void
  onStart: () => void
  onClose: () => void
}) {
  return (
    <div className="route-card glass">
      <StopList stops={stops} onChange={onStopsChange} onAddStop={onAddStop} onClose={onClose} />
      {routes.map((route, i) => (
        <button key={route.id} className={`route-row${route.id === selectedId ? ' selected' : ''}`} onClick={() => onSelect(route.id)}>
          <div className="line1">
            <span className="mins">{Math.round(route.seconds / 60)} min</span>
            <span className="dist">{formatDistance(route.meters)}</span>
            {i === 0 && <span className="best">Safest</span>}
          </div>
          <div className="chips">
            <span className="chip" style={{ background: route.nearbyReports ? 'rgba(255,59,48,0.2)' : 'rgba(52,199,89,0.2)' }}>
              <Warning />
              {route.nearbyReports === 0
                ? 'No reports nearby'
                : `${route.nearbyReports} report${route.nearbyReports === 1 ? '' : 's'} nearby`}
            </span>
            <span className="chip" style={{ background: 'rgba(255,204,0,0.3)' }}>
              <Bulb />
              {Math.round(route.litFraction * 100)}% lit
            </span>
            <span className="chip" style={{ background: 'rgba(10,132,255,0.2)' }}>
              <People />
              {crowdLabel(route.crowdLevel)}
            </span>
          </div>
        </button>
      ))}
      <div className="row">
        <button className="btn-glass glass glass-interactive" onClick={onShare}>
          <ShareIcon className="icon-sm" /> {sharing ? 'Sharing' : 'Share'}
        </button>
        <button className="btn-prominent green" style={{ flex: 1 }} disabled={!selectedId} onClick={onStart}>
          ▲ Start
        </button>
      </div>
    </div>
  )
}

/** More stops make the card too tall to leave any map showing. */
export const MAX_STOPS = 5
const ROW = 40

/**
 * Where the trip starts, then each stop: drag a handle to reorder, tap − to remove. The new order
 * is handed back once the drag ends, so the route is planned once per move.
 */
function StopList({
  stops,
  onChange,
  onAddStop,
  onClose,
}: {
  stops: Destination[]
  onChange: (s: Destination[]) => void
  onAddStop: () => void
  onClose: () => void
}) {
  const [draft, setDraft] = useState<Destination[] | null>(null)
  const [dragging, setDragging] = useState<{ id: string; offset: number } | null>(null)
  const drag = useRef({ startY: 0, moved: 0 })
  const shown = draft ?? stops

  function onPointerDown(e: React.PointerEvent, id: string) {
    e.currentTarget.setPointerCapture(e.pointerId)
    drag.current = { startY: e.clientY, moved: 0 }
    setDraft(stops)
    setDragging({ id, offset: 0 })
  }

  // Follows the finger, swapping the stop with its neighbor once it is dragged halfway over it.
  function onPointerMove(e: React.PointerEvent) {
    if (!dragging || !draft) return
    const order = [...draft]
    let i = order.findIndex((s) => s.id === dragging.id)
    let offset = e.clientY - drag.current.startY - drag.current.moved * ROW
    while (offset > ROW / 2 && i < order.length - 1) {
      ;[order[i], order[i + 1]] = [order[i + 1], order[i]]
      i++
      drag.current.moved++
      offset -= ROW
    }
    while (offset < -ROW / 2 && i > 0) {
      ;[order[i], order[i - 1]] = [order[i - 1], order[i]]
      i--
      drag.current.moved--
      offset += ROW
    }
    setDraft(order)
    setDragging({ id: dragging.id, offset })
  }

  function onPointerUp() {
    if (draft && draft.some((s, i) => s.id !== stops[i].id)) onChange(draft)
    setDraft(null)
    setDragging(null)
  }

  function move(id: string, step: number) {
    const i = stops.findIndex((s) => s.id === id)
    if (i + step < 0 || i + step >= stops.length) return
    const order = [...stops]
    ;[order[i], order[i + step]] = [order[i + step], order[i]]
    onChange(order)
  }

  return (
    <div className="stop-list">
      {/* The close button sits on this row only, so the stop rows below use the card's full width. */}
      <div className="stop-row start">
        <Locate className="icon-sm" /> <span className="stop-name">My Location</span>
        <button className="circle glass glass-interactive" style={{ width: 40, height: 40 }} onClick={onClose} aria-label="End">
          <Close className="icon" />
        </button>
      </div>
      {shown.map((stop, i) => {
        const isDragging = dragging?.id === stop.id
        return (
          <div
            key={stop.id}
            className={`stop-row${isDragging ? ' dragging' : ''}`}
            style={isDragging ? { transform: `translateY(${dragging.offset}px)` } : undefined}
          >
            <span className="stop-badge">{i + 1}</span>
            <span className="stop-name">{stop.name}</span>
            {shown.length > 1 && (
              <>
                <button
                  className="stop-handle"
                  aria-label={`Move ${stop.name}. Use the up and down arrow keys.`}
                  onPointerDown={(e) => onPointerDown(e, stop.id)}
                  onPointerMove={onPointerMove}
                  onPointerUp={onPointerUp}
                  onPointerCancel={onPointerUp}
                  onKeyDown={(e) => {
                    if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
                      e.preventDefault()
                      move(stop.id, e.key === 'ArrowUp' ? -1 : 1)
                    }
                  }}
                >
                  <svg viewBox="0 0 24 24" width="20" height="20" stroke="currentColor" strokeWidth="2" strokeLinecap="round">
                    <path d="M4 8h16M4 12h16M4 16h16" />
                  </svg>
                </button>
                <button className="stop-remove" onClick={() => onChange(stops.filter((s) => s.id !== stop.id))} aria-label={`Remove ${stop.name}`}>
                  −
                </button>
              </>
            )}
          </div>
        )
      })}
      {stops.length < MAX_STOPS && (
        <button className="stop-row add" onClick={onAddStop}>
          <span className="stop-add-icon">+</span> Add Stop
        </button>
      )}
    </div>
  )
}
