import { useCallback, useEffect, useState } from 'react'
import { checkReport } from './data'
import { supabase } from './supabase'

export type Comment = { id: string; body: string; created_at: string; votes: number; voted: boolean; mine: boolean }

/**
 * One report's upvotes and comment section (009_comments_and_votes.sql). Comments are anonymous
 * to other students, like reports, and are checked the same way before they're posted.
 */
export function useDiscussion(reportId: string) {
  const [votes, setVotes] = useState(0)
  const [voted, setVoted] = useState(false)
  const [comments, setComments] = useState<Comment[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    let stopped = false
    ;(async () => {
      const [counts, discussion] = await Promise.all([
        supabase.rpc('report_vote_counts', { ids: [reportId] }),
        supabase.rpc('report_discussion', { report: reportId }),
      ])
      if (stopped) return
      if (counts.error || discussion.error) setError("Couldn't load comments.")
      const row = (counts.data as { votes: number; voted: boolean }[] | null)?.[0]
      setVotes(row?.votes ?? 0)
      setVoted(row?.voted ?? false)
      setComments((discussion.data as Comment[] | null) ?? [])
      setLoading(false)
    })()
    return () => {
      stopped = true
    }
  }, [reportId])

  /** Upvotes the report, or takes the upvote back. */
  const toggleVote = useCallback(async () => {
    const was = voted
    setVoted(!was)
    setVotes((v) => v + (was ? -1 : 1))
    const { error } = was
      ? await supabase.from('report_votes').delete().eq('report_id', reportId)
      : await supabase.from('report_votes').insert({ report_id: reportId })
    if (error) {
      setVoted(was)
      setVotes((v) => v + (was ? 1 : -1))
      setError("Couldn't save your upvote.")
    }
  }, [voted, reportId])

  const toggleCommentVote = useCallback(async (comment: Comment) => {
    const flip = (was: boolean) =>
      setComments((list) => list.map((c) => (c.id === comment.id ? { ...c, voted: !was, votes: c.votes + (was ? -1 : 1) } : c)))
    flip(comment.voted)
    const { error } = comment.voted
      ? await supabase.from('comment_votes').delete().eq('comment_id', comment.id)
      : await supabase.from('comment_votes').insert({ comment_id: comment.id })
    if (error) {
      flip(!comment.voted)
      setError("Couldn't save your upvote.")
    }
  }, [])

  /** Posts a comment after the same check reports get. Returns why it can't be posted, or null once it is. */
  const post = useCallback(
    async (text: string): Promise<string | null> => {
      const body = text.trim().slice(0, 500)
      if (!body) return null
      const reason = await checkReport('', body)
      if (reason) return reason
      const id = crypto.randomUUID()
      const { error } = await supabase.from('report_comments').insert({ id, report_id: reportId, body })
      if (error) throw error
      setComments((list) => [...list, { id, body, created_at: new Date().toISOString(), votes: 0, voted: false, mine: true }])
      return null
    },
    [reportId],
  )

  const remove = useCallback(async (comment: Comment) => {
    const { error } = await supabase.from('report_comments').delete().eq('id', comment.id)
    if (error) setError("Couldn't delete your comment.")
    else setComments((list) => list.filter((c) => c.id !== comment.id))
  }, [])

  return { votes, voted, comments, loading, error, toggleVote, toggleCommentVote, post, remove }
}
