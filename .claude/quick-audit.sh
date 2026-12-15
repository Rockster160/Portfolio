#!/bin/bash
# Gathers everything a quick audit reads: the stretch since the last audit of
# either kind, and what happened in it.
#
# Usage: bash .claude/quick-audit.sh          # the window and what's in it
#        bash .claude/quick-audit.sh --done   # the run finished; start the next one here
#
# The window opens where the last audit closed: the newest Daily Audit prompt
# (that report covered everything up to the minute it was posted) or the last
# quick audit to finish, whichever is later. It closes at the moment this runs.
#
# That closing moment is held as PENDING and only becomes the next run's start
# on `--done`. A run that dies halfway leaves its window to be read again,
# rather than marking hours as audited that nothing ever finished going over.
#
# The marks live in the repo's common git dir, so every worktree of this
# checkout shares one "last ran". Reads go through prod-query.sh, so nothing
# here can write to production.
set -euo pipefail

cd "$(dirname "$0")/.."

MARKS="$(cd "$(git rev-parse --git-common-dir)" && pwd)/quick-audit"
LAST="${MARKS}/last_run"
PENDING="${MARKS}/pending"
mkdir -p "$MARKS"

if [ "${1:-}" = "--done" ]; then
  [ -s "$PENDING" ] || { echo "no quick audit is in progress" >&2; exit 1; }
  mv "$PENDING" "$LAST"
  echo "next quick audit starts at $(cat "$LAST") UTC"
  exit 0
fi

[ -z "${1:-}" ] || { echo "usage: quick-audit.sh [--done]" >&2; exit 1; }

query() { PROD_QUERY_FLAGS="-A -t" bash .claude/prod-query.sh "$1"; }
table() { bash .claude/prod-query.sh "$1"; }
# Free text with newlines in it is unreadable as a table, so those come out as CSV.
csv()   { bash .claude/prod-query.sh "COPY ($1) TO STDOUT (FORMAT csv, HEADER)"; }

# Failed prompts never reached the Mac, so they reviewed nothing.
DAILY=$(query "SELECT to_char(max(m.created_at), 'YYYY-MM-DD HH24:MI:SS')
               FROM messages m JOIN conversations c ON c.id = m.conversation_id
               WHERE c.name = 'Daily Audit' AND m.direction = 0 AND m.state <> 3
                 AND m.metadata->>'daily_audit' = 'true';" | tr -d '\n')
QUICK=$(cat "$LAST" 2>/dev/null || true)
FROM=$(printf "%s\n%s\n" "$DAILY" "$QUICK" | sort | tail -1)
[ -n "$FROM" ] || { echo "no audit has ever run, so there is no window to start from" >&2; exit 1; }
TO=$(date -u +"%Y-%m-%d %H:%M:%S")
echo "$TO" > "$PENDING"

SPAN="m.created_at >= '${FROM}' AND m.created_at < '${TO}'"
ZONE="America/Denver"

echo "=== WINDOW ==="
query "SELECT to_char(timestamp '${FROM}' AT TIME ZONE 'UTC' AT TIME ZONE '${ZONE}', 'Dy Mon DD HH12:MI AM')
         || ' to ' ||
       to_char(timestamp '${TO}' AT TIME ZONE 'UTC' AT TIME ZONE '${ZONE}', 'Dy Mon DD HH12:MI AM')
         || ' (Denver)   UTC: ${FROM} .. ${TO}';"
echo "opened by: $([ "$FROM" = "$QUICK" ] && echo "the last quick audit" || echo "the Daily Audit")"

echo ""
echo "=== MESSAGES PER CONVERSATION (0 = person, 1 = companion) ==="
table "SELECT c.id, c.name, c.mode, u.username AS person, m.direction, count(*)
       FROM messages m JOIN conversations c ON c.id = m.conversation_id JOIN users u ON u.id = m.user_id
       WHERE ${SPAN} AND c.name <> 'Daily Audit'
       GROUP BY 1, 2, 3, 4, 5 ORDER BY 1, 5;"

echo ""
echo "=== NOTES LEFT FOR THE AUDIT, each with the companion message it was written under ==="
csv "SELECT n.id, to_char(n.created_at AT TIME ZONE 'UTC' AT TIME ZONE '${ZONE}', 'HH12:MI AM') AS at,
              c.name AS thread, n.body AS note, prev.id AS under, left(prev.body, 300) AS under_body
       FROM messages n
       JOIN conversations c ON c.id = n.conversation_id
       LEFT JOIN LATERAL (
         SELECT p.id, p.body FROM messages p
         WHERE p.conversation_id = n.conversation_id AND p.direction = 1 AND p.created_at < n.created_at
           AND p.metadata->>'hidden' IS DISTINCT FROM 'true'
           AND p.metadata->>'kind' IS DISTINCT FROM 'familiar_activity'
         ORDER BY p.created_at DESC LIMIT 1
       ) prev ON true
       WHERE n.direction = 0 AND n.metadata->>'kind' = 'audit_note'
         AND n.created_at >= '${FROM}' AND n.created_at < '${TO}'
       ORDER BY n.created_at"

echo ""
echo "=== FAMILIAR TRANSCRIPT (seeds cut short; d 0 = person, 1 = companion) ==="
csv "SELECT m.id, c.name AS thread, m.direction AS d,
            to_char(m.created_at AT TIME ZONE 'UTC' AT TIME ZONE '${ZONE}', 'HH24:MI') AS at,
            m.metadata->>'kind' AS kind, m.metadata->>'talent_name' AS talent,
            left(m.body, CASE WHEN m.metadata->>'hidden' = 'true' THEN 300 ELSE 1500 END) AS body
     FROM messages m JOIN conversations c ON c.id = m.conversation_id
     WHERE ${SPAN} AND c.mode = 3
     ORDER BY c.id, m.id"

echo ""
echo "=== TALENT RUNS (what actually happened, and when) ==="
csv "SELECT a.id, c.name AS thread,
            to_char(a.created_at AT TIME ZONE 'UTC' AT TIME ZONE '${ZONE}', 'HH24:MI:SS') AS at,
            a.talent_name, a.ok, a.payload::text AS payload, left(a.error_message, 200) AS error,
            a.dispelled_at IS NOT NULL AS dispelled
     FROM familiar_activities a LEFT JOIN conversations c ON c.id = a.conversation_id
     WHERE a.created_at >= '${FROM}' AND a.created_at < '${TO}'
     ORDER BY a.id"

echo ""
echo "=== CLAIMS CAUGHT WITH NOTHING BEHIND THEM ==="
table "SELECT m.id, c.name AS thread, m.metadata->'unbacked_claims' AS unbacked,
              m.metadata->>'retracted_claim' AS retracted, left(m.body, 200) AS body
       FROM messages m JOIN conversations c ON c.id = m.conversation_id
       WHERE ${SPAN} AND (m.metadata ? 'unbacked_claims' OR m.metadata ? 'retracted_claim')
       ORDER BY m.id;"


echo ""
echo "=== ERRORS REPORTED (ignored ones left out) ==="
table "SELECT count(*), min(e.id) AS sample_id, e.layer, e.section, e.error_class,
              left(max(e.message), 160) AS message, count(e.channel) AS announced
       FROM error_reports e
       WHERE e.created_at >= '${FROM}' AND e.created_at < '${TO}'
         AND e.fingerprint NOT IN (SELECT fingerprint FROM error_statuses WHERE status = 1)
       GROUP BY e.fingerprint, e.layer, e.section, e.error_class ORDER BY 1 DESC;"
