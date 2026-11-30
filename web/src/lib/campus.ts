import { createContext, useContext, useEffect, useState } from 'react'
import { config } from './config'
import { replaceStreetlights } from './streetlights'
import { supabase } from './supabase'

export type CampusResource = { label: string; detail: string; phone: string | null; url: string | null; source_url: string | null }
export type CampusSection = { title: string; footer: string | null; items: CampusResource[] }

/**
 * A school using Let Me Know, from the `campuses` table (006_campuses.sql). Set up automatically
 * the first time one of its students signs in.
 */
export type Campus = {
  domain: string
  name: string | null
  short_name: string | null
  lat: number | null
  lng: number | null
  police_name: string | null
  police_phone: string | null
  resources: CampusSection[]
  status: 'pending' | 'generating' | 'ready' | 'failed'
  /** Streetlight lookup (campus-streetlights); 'none' means no data exists near campus. */
  streetlights_status: 'pending' | 'generating' | 'ready' | 'none' | 'failed' | null
  /** Where the streetlight data came from, e.g. "City of Berkeley open data". */
  streetlights_source: string | null
  streetlights_url: string | null
}

/** jane@g.ucla.edu → ucla.edu (same rule as public.campus_of). */
export function campusDomain(email: string | undefined | null) {
  return email?.trim().toLowerCase().match(/([a-z0-9-]+\.edu)$/)?.[1] ?? null
}

/**
 * The signed-in student's campus. A campus seen for the first time is looked up by the
 * campus-info Edge Function (about a minute); this asks for it once and checks back every few seconds.
 */
export function useCampusLoader(email: string | undefined) {
  const [campus, setCampus] = useState<Campus | null>(null)

  useEffect(() => {
    const domain = campusDomain(email)
    if (!domain) return
    let stopped = false
    let askedForLookup = false
    let timer: ReturnType<typeof setTimeout> | undefined
    let tries = 0

    // The campus's own streetlights: bundled for UC Berkeley, downloaded for everyone else once
    // campus-streetlights has found them (asking it to look the first time).
    let askedForLights = false
    let lightTries = 0
    async function loadStreetlights(row: Campus) {
      if (stopped || row.domain === 'berkeley.edu') return
      if (lightTries === 0) replaceStreetlights([])
      if (row.streetlights_status === 'ready') {
        try {
          const response = await fetch(`${config.supabaseUrl}/storage/v1/object/public/streetlights/${row.domain}.json`)
          if (response.ok && !stopped) replaceStreetlights(await response.json())
        } catch {
          // No glow and no "% lit" without the data; routes still work.
        }
        return
      }
      if (!row.streetlights_status || row.streetlights_status === 'none' || (row.streetlights_status === 'failed' && askedForLights) || ++lightTries > 60) return
      if (!askedForLights && row.streetlights_status !== 'generating') {
        askedForLights = true
        await supabase.functions.invoke('campus-streetlights')
      } else {
        await new Promise((resolve) => (timer = setTimeout(resolve, 5000)))
      }
      if (stopped) return
      const { data } = await supabase.from('campuses').select().eq('domain', row.domain).maybeSingle()
      if (data) {
        setCampus(data as Campus)
        loadStreetlights(data as Campus)
      }
    }

    async function check() {
      const { data } = await supabase.from('campuses').select().eq('domain', domain).maybeSingle()
      if (stopped) return
      const row = data as Campus | null
      setCampus(row)
      if (row?.status === 'ready') {
        loadStreetlights(row)
        return
      }
      if ((row?.status === 'failed' && askedForLookup) || ++tries > 60) return
      if (!askedForLookup && row?.status !== 'generating') {
        askedForLookup = true
        await supabase.functions.invoke('campus-info')
        if (!stopped) check()
        return
      }
      timer = setTimeout(check, 5000)
    }
    check()
    return () => {
      stopped = true
      clearTimeout(timer)
    }
  }, [email])

  return campus
}

export const CampusContext = createContext<Campus | null>(null)
export const useCampus = () => useContext(CampusContext)
