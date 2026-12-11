import type { Pool } from '../types'

export const EMPTY: Pool = { isOn: false, bartenders: {}, waiting: 0, queue: 0 }

export type Bartender = { cta: boolean; status: string; type: string; emoji: string; ticket: string; repo: string; name: string; isOld: boolean }

// `!🍸 [MIDI-1] [Dev] Ticket title` or `🍸 [Idle] repo` (made by bouncer-title); before 0.10.5 `![Dev] 🍸 MIDI-1 repo`
// or `[Idle] 🔧 repo`, read until the Bouncer renames them. The emoji is the type: 🍸 Ticket, 🔧 Skill, 🧹 Cleanup.
const TYPES: Record<string, string> = { '🍸': 'Ticket', '🔧': 'Skill', '🧹': 'Cleanup' }
const BARTENDER = /^(!)?(🍸|🔧|🧹) \[([^\]\s]+)\](?: \[([^\]]+)\])? (.+)$/u
const OLD_BARTENDER = /^(!)?\[([^\]]+)\] (🍸|🔧|🧹) (?:(\S+) )?(\S+)$/u
// `!2 🚪 Bouncer rounds`, or `!2 🚪 Bouncer rounds oncall` for a lane Bouncer; a title from before 0.10.4 has no repo.
export const BOUNCER = /^(?:!(\d+) )?🚪 Bouncer(?: \S+(?: ([a-z0-9-]+))?)?$/

export const parseBartender = (title: string): Bartender | undefined => {
  const n = BARTENDER.exec(title)
  // `🍸 [Idle] repo` has one bracket: the status; `🍸 [KEY] [Dev] title` has the ticket, then the status.
  if (n) {
    const emoji = n[2] ?? '🍸', isIdle = n[4] === undefined
    return { cta: n[1] === '!', status: isIdle ? n[3] ?? '' : n[4] ?? '', type: TYPES[emoji] ?? 'Ticket', emoji,
      ticket: isIdle ? '' : n[3] ?? '', repo: isIdle ? n[5] ?? '' : '', name: isIdle ? '' : n[5] ?? '', isOld: false }
  }
  const m = OLD_BARTENDER.exec(title)
  return m ? { cta: m[1] === '!', status: m[2] ?? '', type: TYPES[m[3] ?? ''] ?? 'Ticket', emoji: m[3] ?? '🍸', ticket: m[4] ?? '', repo: m[5] ?? '', name: '', isOld: true } : undefined
}

/** A Bartender's title in the format it came in, with the status and CTA given. */
const titleOf = (b: Bartender, status: string, cta: boolean) => b.isOld
  ? `${cta ? '!' : ''}[${status}] ${b.emoji} ${b.ticket ? `${b.ticket} ` : ''}${b.repo}`
  : !b.ticket ? `${cta ? '!' : ''}${b.emoji} [${status}] ${b.repo}`
  : `${cta ? '!' : ''}${b.emoji} [${b.ticket}] [${status}] ${b.name}`

/** The pool after the Bouncer renamed a session; unchanged for any other title. */
export const renamed = (pool: Pool, sessionId: string, title: string): Pool => {
  const own = BOUNCER.exec(title)
  if (sessionId === 'self' && own) return { ...pool, isOn: true, waiting: Number(own[1] ?? 0), lane: own[2] ?? '', ...selfKey(title) }
  const b = parseBartender(title)
  if (!b) return pool
  // A last report belongs to the old task: drop it when the session goes idle or takes another ticket.
  const old = parseBartender(pool.bartenders[sessionId] ?? '')
  const isNew = b.status === 'Idle' || old?.ticket !== b.ticket
  const { [sessionId]: _, ...reports } = pool.reports ?? {}
  const { [sessionId]: __, ...notes } = pool.notes ?? {}
  const { [sessionId]: ___, ...reportTexts } = pool.reportTexts ?? {}
  return { ...pool, isOn: true, bartenders: { ...pool.bartenders, [sessionId]: title },
    reports: isNew ? reports : pool.reports, notes: isNew ? notes : pool.notes, reportTexts: isNew ? reportTexts : pool.reportTexts }
}

export const archived = (pool: Pool, sessionId: string): Pool => {
  const { [sessionId]: _, ...rest } = pool.bartenders
  return { ...pool, bartenders: rest }
}

/** One band column: an active Bartender, or all idle Bartenders. `label` grey, `value` bold, the sub-line comes from its last report. */
export type Column = { key: string; dot: string; label: string; value: string; ticket: string; ids: string[] }

// Traffic light, in band order: needs the user, works, holds a ticket with no turn running, idle and free for work.
const DOTS = ['🔴', '🟡', '⚪', '🟢']

/** A Bartender's dot from its title, its last report STATUS and whether its session runs a turn (the mapping is in SKILL.md, "Band"). */
// Green is only free: a Bartender with a ticket still holds it (open PR, a gate, ledger items) until the Bouncer sets it Idle.
export const dot = (b: Bartender, report?: string, isRunning?: boolean) =>
  b.cta ? '🔴'
  : b.status === 'Idle' ? '🟢'
  : report === 'NEEDS_INPUT' || report === 'BLOCKED' ? '🔴'
  : isRunning === false ? '⚪'
  : '🟡'

const byDot = <T extends { dot: string }>(a: T, b: T) => DOTS.indexOf(a.dot) - DOTS.indexOf(b.dot)

/** Each Bartender's dot, in band order. */
export const dots = (bartenders: Readonly<Record<string, string>>, reports: Readonly<Record<string, string>> = {}, running: Readonly<Record<string, boolean>> = {}) =>
  Object.entries(bartenders).flatMap(([id, t]) => { const b = parseBartender(t); return b ? [{ dot: dot(b, reports[id], running[id]) }] : [] })
    .sort(byDot).map(d => d.dot)

/** Active Bartenders one card each, red first (title `🟡 MIDI-1`, subtitle `Dev`); all idle ones in one `N idle` card, last. */
export const columns = (bartenders: Readonly<Record<string, string>>, reports: Readonly<Record<string, string>> = {}, running: Readonly<Record<string, boolean>> = {}): Column[] => {
  const active: Column[] = []
  const idle: string[] = []
  for (const [id, title] of Object.entries(bartenders)) {
    const b = parseBartender(title)
    if (!b) continue
    if (b.status === 'Idle' && !b.cta) { idle.push(id); continue }
    const d = dot(b, reports[id], running[id])
    // A task with no ticket shows its repo as the value.
    active.push({ key: `act:${id}`, dot: d, label: b.status, value: `${d} ${b.ticket || b.repo}`, ticket: b.ticket, ids: [id] })
  }
  active.sort(byDot)
  return idle.length ? [...active, { key: 'idle', dot: '🟢', label: '', value: `🟢 ${idle.length} idle`, ticket: '', ids: idle }] : active
}

/** A report's sub-line: the wait reason (its QUESTION) when the Bartender waits on the user, else its RESULT. */
export const reportLine = (r: Report) =>
  ((r.status === 'NEEDS_INPUT' || r.status === 'BLOCKED') && r.question ? r.question : r.result) ?? ''

/** A linked session as the band uses it (from `list_sessions`). */
export type SessionRow = { id: string; title: string; isRunning: boolean; cwd?: string; branch?: string; at?: string; pr?: { number: number; state?: string }; startedBy?: string }

// A tool result as a JSON value: a string result arrives JSON-encoded once more, and text blocks are joined.
const toolValue = (raw: string): unknown => {
  const parse = (t: string): unknown => { try { return JSON.parse(t) } catch { return undefined } }
  let v = parse(raw)
  if (typeof v === 'string') v = parse(v)
  const blocks = (x: unknown) => Array.isArray(x) && x.length > 0 && x.every(b => (b as { type?: unknown })?.type === 'text')
  if (v && typeof v === 'object' && !Array.isArray(v) && blocks((v as { content?: unknown }).content)) v = (v as { content: unknown }).content
  if (blocks(v)) v = parse((v as Array<{ text: string }>).map(b => b.text).join(''))
  return v
}

/**
 * The Bouncer's linked sessions from `list_sessions {linked: true}` (a JSON array, maybe in MCP text blocks or a JSON
 * string): id, title, whether a turn runs, its folder and branch, its last activity and its PR. Undefined when the text is not such a list.
 */
export const sessionRows = (raw: string): SessionRow[] | undefined => {
  const v = toolValue(raw)
  if (!Array.isArray(v)) return undefined
  return v.flatMap(r => typeof r?.sessionId === 'string' && typeof r?.title === 'string' ? [{
    id: r.sessionId as string, title: r.title as string, isRunning: r.isRunning === true,
    ...(typeof r.cwd === 'string' ? { cwd: r.cwd } : {}),
    ...(typeof r.branch === 'string' && r.branch ? { branch: r.branch } : {}),
    ...(typeof r.lastActivityAt === 'string' ? { at: r.lastActivityAt } : {}),
    ...(typeof r.prNumber === 'number' ? { pr: { number: r.prNumber, ...(typeof r.prState === 'string' ? { state: r.prState.toLowerCase() } : {}) } } : {}),
    ...(typeof r.startedBy === 'string' ? { startedBy: r.startedBy } : {}),
  }] : [])
}

/** The title in a `get_session` result (in the CLI, `bouncer-sessions get self`); '' when it has none. */
export const selfTitle = (raw: string) => {
  const title = (toolValue(raw) as { title?: unknown } | undefined)?.title
  return typeof title === 'string' ? title : ''
}

/** The lane in a `get_session` result's Bouncer title; '' for a Bouncer with no lane or any other title. */
export const selfLane = (raw: string) => BOUNCER.exec(selfTitle(raw))?.[2] ?? ''

/**
 * This Bouncer's own rows: `list_sessions {linked: true}` omits this session, so a row whose `startedBy` names another
 * listed session belongs to someone else in the family (another lane Bouncer's Bartender, a Bartender's own session).
 */
export const ownRows = (rows: readonly SessionRow[]) => {
  const ids = new Set(rows.map(r => r.id))
  return rows.filter(r => r.startedBy === undefined || !ids.has(r.startedBy))
}

/**
 * A PR's full GitHub URL from texts that carry one (a report, the ticket's ledger lines); undefined when none names
 * PR `n`. Never built from a folder's remote: a Bartender's PR may live in another repo than its folder.
 */
export const prUrl = (n: number, texts: readonly string[]) => prUrls(texts).find(u => u.endsWith(`/pull/${n}`))

/** The session's own PR while it is open, or when the ticket's texts name it; a merged or closed PR of an earlier task drops off. */
export const ownPr = (pr: { number: number; state?: string } | undefined, texts: readonly string[]) =>
  pr && (!/^(merged|closed)$/i.test(pr.state ?? '') || prUrl(pr.number, texts)) ? pr : undefined

/** Each distinct full GitHub PR URL in the texts, in order. */
export const prUrls = (texts: readonly string[]) =>
  [...new Set(texts.flatMap(t => [...t.matchAll(/https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+/g)].map(m => m[0])))]

/**
 * The ledger lines of one ticket's record: `/<path>/<KEY>.md: ...`, or `<repo>-<branch>.md` for work named by its
 * branch's end. When records of two repos end in the same name, the one of `repo` (any case) wins; with no repo or
 * no record of it, all of them stay.
 */
export const ticketLedger = (lines: readonly string[], ticket: string, repo?: string) => {
  if (!ticket) return []
  const name = (l: string) => /\/([^/]+)\.md:/.exec(l)?.[1] ?? ''
  const exact = lines.filter(l => name(l) === ticket)
  const ends = lines.filter(l => name(l) !== ticket && name(l).endsWith(`-${ticket}`))
  const mine = repo ? ends.filter(l => name(l).toLowerCase().startsWith(`${repo.toLowerCase()}-`)) : []
  return [...exact, ...(new Set(ends.map(name)).size > 1 && mine.length > 0 ? mine : ends)]
}

/** The next step of a ticket's first open ledger item (`... | next: review, then merge | 2026-11-26`). */
export const ledgerNext = (lines: readonly string[]) =>
  lines.filter(l => l.includes(': - [open] ')).map(l => /\| next: (.*?) \| \d{4}-\d{2}-\d{2}\s*$/.exec(l)?.[1]?.trim()).find(Boolean)

/** The full URLs of a ticket's open `pr` ledger items, in order. */
export const openPrUrls = (lines: readonly string[], ticket: string) =>
  prUrls(ticketLedger(lines, ticket).filter(l => /: - \[open\] pr \| /.test(l)))

/** `gh pr view --json state,baseRefName` output as the band's PR state and base; undefined when it does not parse. */
export const prInfo = (json: string): { state?: string; base?: string } | undefined => {
  try {
    const v = JSON.parse(json) as { state?: unknown; baseRefName?: unknown }
    return { ...(typeof v.state === 'string' ? { state: v.state.toLowerCase() } : {}), ...(typeof v.baseRefName === 'string' ? { base: v.baseRefName } : {}) }
  } catch { return undefined }
}

/** Time since `at`, short: `3s`, `14m`, `2h`, `3d`. */
export const ago = (at: string, now: number) => {
  const s = Math.max(1, Math.floor((now - Date.parse(at)) / 1000))
  return s < 60 ? `${s}s` : s < 3600 ? `${Math.floor(s / 60)}m` : s < 86400 ? `${Math.floor(s / 3600)}h` : `${Math.floor(s / 86400)}d`
}

/** A PR's glyph and colour by its GitHub state, as the Rounds row: green open, purple merged, grey closed. */
export const prMark = (state?: string): [string, string] =>
  state === 'merged' ? ['⤵', 'merged'] : state === 'closed' ? ['×', 'inactive'] : ['⑂', state === 'open' ? 'success' : 'inactive']

/** A queue line (`KEY | repo | mode | note`) as `KEY · repo · mode`. */
export const queueSummary = (line: string) => line.split('|').slice(0, 3).map(s => s.trim()).filter(Boolean).join(' · ')

/** A `bouncer-ledger` line (`/r/KEY.md: - [open] kind | key | ... | next: x | date`) as its record, kind, key and next step. */
export const ledgerItem = (line: string) => {
  const m = /([^/]+)\.md: - \[open\] (\S+) \| (.+?) \|.*\| next: (.*?) \| \d{4}-\d{2}-\d{2}\s*$/.exec(line)
  return m ? { record: m[1]!, kind: m[2]!, key: m[3]!, next: m[4]! } : undefined
}

export const queueLines = (text: string) => text.split('\n').filter(l => l.trim() !== '')

/** A `questions.md` line (`<TICKET> | <session_id> | <question>[ | Options: A=<x>; B=<y>][ | Pick: <a>][ | Default: <b>][ | at: <ISO time>]`)
 *  as its parts; `at` is absent in a line an earlier version wrote, and no Options means yes/no. Options, Pick and Default
 *  are their own fields, kept verbatim: the pane's answer buttons send Pick and Default. */
export const questionItem = (line: string) => {
  const m = / \| at: (\S+)\s*$/.exec(line)
  const [ticket = '', id = '', ...q] = (m ? line.slice(0, m.index) : line).split('|').map(s => s.trim())
  const last = (name: string) => q.length > 1 && q[q.length - 1]!.startsWith(`${name}:`) ? q.pop()!.slice(name.length + 1).trim() : undefined
  const dflt = last('Default')
  const pick = last('Pick')
  const options = last('Options')
  return { ticket, id, question: q.join(' | '), options, pick, default: dflt, at: m?.[1] }
}

/** An undecided item's answers on one line: each option (yes and no when it has none), the pick marked; a pick that is
 *  no option follows as `pick: <a>`. */
export const optionsLine = (q: { options?: string; pick?: string }) => optionsList(q).join(' · ')

/** The answers of optionsLine, one an item: the terminal pane draws one a line. */
export const optionsList = (q: { options?: string; pick?: string }) => {
  const opts = (q.options ?? 'yes; no').split(';').map(s => s.trim()).filter(Boolean)
  const pick = q.pick?.trim().toLowerCase()
  const isPick = (o: string) => pick !== undefined && [o.split('=')[0]!, o.slice(o.indexOf('=') + 1)].some(x => x.trim().toLowerCase() === pick)
  const marked = opts.map(o => isPick(o) ? `${o} (pick)` : o)
  return [...marked, ...(q.pick !== undefined && !opts.some(isPick) ? [`pick: ${q.pick}`] : [])]
}

/**
 * The `bouncer-questions add` line for a Bartender's QUESTION: `Options:`, `Pick:` and `Default:` in its text (any case,
 * with a colon; `default <x>` with no colon only at the end, after `(`, `,`, `;` or `.`) become their own fields. A `|`
 * becomes `/`, as a field cannot hold one. Options that `add` would refuse (not two or more `<key>=<text>`) stay in the question.
 */
export const askLine = (ticket: string, id: string, text: string) => {
  // Strip prose punctuation, and a bracket only when it has no partner in the value: `foo()` keeps its brackets.
  const clean = (s: string) => {
    let t = s.replace(/\|/g, '/')
    for (;;) {
      let v = t.replace(/^\s+|[\s.,;]+$/g, '')
      const open = v.split('(').length, close = v.split(')').length
      if (v.startsWith('(') && open > close) v = v.slice(1)
      else if (v.endsWith(')') && close > open) v = v.slice(0, -1)
      if (v === t) return v
      t = v
    }
  }
  let rest = text.trim()
  const fields: Record<string, string> = {}
  const labels = [...rest.matchAll(/\b(options|pick|default):\s*/gi)]
  labels.forEach((l, i) => {
    const value = clean(rest.slice(l.index! + l[0].length, labels[i + 1]?.index ?? rest.length))
    if (value) fields[l[1]!.toLowerCase()] = value
  })
  if (labels.length) rest = rest.slice(0, labels[0]!.index)
  else {
    const d = /[(,;.]\s*default\s+([^()|;]+?)\)?\s*\.?$/i.exec(rest)
    if (d) { fields.default = clean(d[1]!); rest = rest.slice(0, d.index + 1) }
  }
  let question = clean(rest.replace(/[,;(]\s*$/, '')) || clean(text)
  const opts = fields.options?.split(';') ?? []
  if (fields.options && (opts.length < 2 || !opts.every(o => /^\s*[A-Za-z0-9]+\s*=\s*[^\s=]/.test(o)))) {
    question = `${question} Options: ${fields.options}`
    delete fields.options
  }
  return [ticket, id, question, ...(['options', 'pick', 'default'] as const).flatMap(k => fields[k] ? [`${k[0]!.toUpperCase()}${k.slice(1)}: ${fields[k]}`] : [])].join(' | ')
}

/** `questions.md` lines as session id to its oldest question, in file order. */
export const questionsBySession = (text: string): Record<string, string> => {
  const out: Record<string, string> = {}
  for (const l of queueLines(text)) {
    const { id, question } = questionItem(l)
    // The first line of a session wins: `self` holds one line a ticket, and the band shows the head.
    if (id && question && !(id in out)) out[id] = question
  }
  return out
}

/** A Bartender's report fields that the band uses (bouncer-report's JSON). */
export type Report = { status: string; ticket: string; linear: string | null; result?: string | null; question?: string | null }

/** The key of a Bouncer title: its repo and its lane ('' for none). Undefined for a title that is no Bouncer's, or one
 *  from before 0.10.4, which names no repo. */
export const selfKey = (title: string): { repo: string; lane: string } | undefined => {
  const m = /^(?:!\d+ )?🚪 Bouncer (\S+)(?: ([a-z0-9-]+))?$/.exec(title)
  return m ? { repo: m[1]!, lane: m[2] ?? '' } : undefined
}

export const bouncerTitle = (n: number, repo: string, lane = '') => `${n ? `!${n} ` : ''}🚪 Bouncer${repo ? ` ${repo}${lane ? ` ${lane}` : ''}` : ''}`

// The status_codes option default in .claude-plugin/plugin.json; keep the two the same.
export const STATUS_CODES = 'Backlog=Bklog; Todo=Todo; In Progress=Dev; In Review=CR; In QA=QA; Done=Done; Canceled=Cxl; Duplicate=Dup; Open=Open; Closed=Done'

/** The status code that a report's LINEAR starts with (a status name or a code), or undefined for free text such as "unchanged". */
export const statusCode = (linear: string, codes = STATUS_CODES): string | undefined => {
  const keys = codes.split(';').flatMap(p => {
    const [name, code] = p.split('=').map(s => s.trim())
    return name && code ? [[name, code], [code, code]] : []
  }).sort((a, b) => b[0]!.length - a[0]!.length)
  const text = linear.trim().toLowerCase()
  return keys.find(([k]) => text.startsWith(k!.toLowerCase()) && !/\w/.test(text[k!.length] ?? ''))?.[1]
}

/**
 * The renames that make the titles match the open questions and the latest report: a Bartender has the `!` CTA
 * exactly when `questions.md` has a line for its session, its status code is the report's LINEAR, and the
 * Bouncer's count is the number of question lines (its own questions use the session id `self`); a lane Bouncer keeps its lane.
 * Only the Bouncer renames: in any other session (a Bartender that runs bouncer-questions) there is nothing to sync.
 */
export const synced = (pool: Pool, questionsText: string, report?: Report, repo = '', codes = STATUS_CODES): Array<[string, string]> => {
  if (!pool.isOn) return []
  const waiting = questionsBySession(questionsText)
  const out: Array<[string, string]> = []
  for (const [id, title] of Object.entries(pool.bartenders)) {
    const b = parseBartender(title)
    if (!b) continue
    const code = report?.linear && b.ticket && b.ticket === report.ticket ? statusCode(report.linear, codes) : undefined
    const status = code ?? b.status
    const next = titleOf(b, status, id in waiting)
    if (next !== title) out.push([id, next])
  }
  const n = queueLines(questionsText).length
  // With no known lane (a reset pool that a Bartender title turned on) a new title would drop the lane: keep the old one.
  if (n !== pool.waiting && pool.lane !== undefined) out.push(['self', bouncerTitle(n, repo, pool.lane)])
  return out
}
