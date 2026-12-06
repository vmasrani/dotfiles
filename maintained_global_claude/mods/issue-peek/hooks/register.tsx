import { atom, read, update } from 'claude-code'
import type { Hook, Register } from 'claude-code'

import type { Peek } from '../types'

const PANE = 'issue-peek'
const KEY = 'issue-links'
const peek = atom({ plugin: 'issue-peek', key: 'peek' } as const, { status: 'empty' } as Peek, {
  shape: 'peek-1',
})

// A #number not already inside a link, a heading anchor, a word or a path.
const REF = /(^|[^\w&[/`#-])#(\d{2,6})\b/g

const linkify = (text: string, repo: string): { text: string; links: string[] } => {
  const links = new Set<string>()
  let inFence = false
  const lines = text.split('\n').map(line => {
    if (/^\s*(```|~~~)/.test(line)) {
      inFence = !inFence
      return line
    }
    if (inFence) return line
    // Leave inline code spans alone: rewrite only the parts between backticks.
    return line
      .split('`')
      .map((part, i) =>
        i % 2 === 1
          ? part
          : part.replace(REF, (_m, lead: string, n: string) => {
              const href = `https://github.com/${repo}/issues/${n}`
              links.add(href)
              return `${lead}[#${n}](${href})`
            }),
      )
      .join('`')
  })
  return { text: lines.join('\n'), links: [...links].slice(0, 256) }
}

// The owner's section of an issue body: everything above the first `---` line.
const summarize = (body: string): string => {
  const top = body.split(/\n-{3,}\s*\n/)[0] ?? ''
  const clean = top.replace(/\r/g, '').trim()
  return clean.length > 2500 ? `${clean.slice(0, 2500).trimEnd()}…` : clean
}

async function show($: Parameters<Hook<'ui.render'>>[0], repo: string, n: number): Promise<void> {
  await update($, peek, (): Peek => ({ status: 'loading', number: n }))
  await $.ui.open({ id: PANE, title: `#${n}` })
  const got = await $.process.run(['gh', 'api', `repos/${repo}/issues/${n}`])
  if (got.exitCode !== 0) {
    const message = got.stderr.trim().split('\n')[0] || `gh exited ${got.exitCode}`
    await update($, peek, (): Peek => ({ status: 'error', number: n, message }))
    return
  }
  const it = JSON.parse(got.stdout) as {
    title: string
    state: string
    body: string | null
    html_url: string
    user: { login: string } | null
    labels: { name: string }[]
    pull_request?: { merged_at: string | null }
  }
  const isPr = it.pull_request !== undefined
  const state = isPr && it.pull_request?.merged_at ? 'merged' : it.state
  await update($, peek, (): Peek => ({
    status: 'ready',
    number: n,
    title: it.title,
    state,
    kind: isPr ? 'PR' : 'issue',
    labels: it.labels.map(l => l.name),
    author: it.user?.login ?? '',
    url: it.html_url,
    summary: summarize(it.body ?? ''),
  }))
}

// Terminal: a tmux popup rendered by glow (bin/peek.zsh). It fails loud outside tmux.
async function popup($: Parameters<Hook<'ui.render'>>[0], repo: string, n: number): Promise<void> {
  const got = await $.process.run([`${$.plugin.root}/bin/peek.zsh`, repo, String(n)])
  if (got.exitCode !== 0) {
    $.ui.toast(`issue-peek: ${got.stderr.trim().split('\n')[0] || `exited ${got.exitCode}`}`)
  }
}

export const register: Register = on => {
  let repo: string | undefined

  on('session.start', async ($, e, next) => {
    const started = await next(e)
    // The project root, not the shell's current folder: a `cd` elsewhere must not lose the repo.
    const root = await $.session.root()
    const got = await $.process.run(['gh', 'repo', 'view', '--json', 'nameWithOwner', '--jq', '.nameWithOwner'], { cwd: root })
    repo = got.exitCode === 0 ? got.stdout.trim() || undefined : undefined
    if (!repo) $.ui.toast(`issue-peek: no GitHub repo at ${root}; #numbers stay plain`)
    return started
  })

  on('ui.render', { component: 'AssistantMessage' }, async ($, e, next) => {
    const here = repo
    if (!here || e.props.isSummary) return next(e)
    const { text, links } = linkify(e.props.text, here)
    if (links.length === 0) return next(e)
    const { Markdown } = $.ui.resolve(e)
    return (
      <Markdown
        key={KEY}
        text={text}
        pressableLinks={links}
        onLinkPress={link => {
          const n = Number(/\/issues\/(\d+)$/.exec(link.href)?.[1])
          if (!Number.isFinite(n)) return undefined
          return e.surface === 'terminal' ? popup($, here, n) : show($, here, n)
        }}
      />
    )
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Markdown } = $.ui.resolve(e)
    const p = await read($, peek)
    if (p.status === 'empty') return <Text dimColor>Click a #number in a reply.</Text>
    if (p.status === 'loading') return <Text dimColor>Loading #{p.number}…</Text>
    if (p.status === 'error')
      return (
        <Box flexDirection="column">
          <Text>Could not load #{p.number}</Text>
          <Text dimColor>{p.message}</Text>
        </Box>
      )
    return (
      <Box flexDirection="column" gap={1}>
        <Box flexDirection="column">
          <Text bold>
            #{p.number} {p.title}
          </Text>
          <Text dimColor>
            {p.kind} · {p.state}
            {p.author ? ` · ${p.author}` : ''}
            {p.labels.length > 0 ? ` · ${p.labels.join(', ')}` : ''}
          </Text>
        </Box>
        <Markdown text={p.summary || '_No description._'} />
        <Markdown dimColor text={`[Open on GitHub](${p.url})`} />
      </Box>
    )
  })
}
