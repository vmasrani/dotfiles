import type { EngineInterface, Register } from 'claude-code'

// One flag, kept across sessions: whether the agent rows under the prompt show.
// Absent means hidden (the default).
const KEY = 'isShown'

const isShown = async ($: EngineInterface) => (await $.store.get(KEY)) === true

const nextState = (args: string, current: boolean) => {
  const word = args.trim().toLowerCase()
  if (word === 'show') return true
  if (word === 'hide') return false
  if (word === '') return !current
  throw new Error(`/agentrows takes "show", "hide" or nothing (to toggle), not "${args.trim()}"`)
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'agentrows',
      description: 'Show or hide the agent rows under the prompt (show | hide | toggle)',
    })
    return next(e)
  })

  on('command.run', { command: 'agentrows' }, async ($, e) => {
    const shown = nextState(e.args, await isShown($))
    await $.store.set(KEY, shown)
    $.ui.invalidate('ui.render')
    return { text: `Agent rows ${shown ? 'shown' : 'hidden'}.` }
  })

  on('ui.render', { component: 'AgentRow' }, async ($, e, next) =>
    (await isShown($)) ? next(e) : next({ ...e, props: { ...e.props, isHidden: true } }),
  )
}
