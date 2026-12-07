import { expect, test } from 'claude-code/testing'

const ROW = {
  plugin: 'agentrows',
  component: 'AgentRow',
  requestId: 'a1',
  props: {
    id: 'a1',
    description: 'Implement the thing',
    type: 'sonnet55-worker-high',
    status: 'waiting',
    kind: 'local_agent',
    taskStatus: 'running',
    label: 'waiting on 1 shell',
    startTime: 0,
    cwd: '/',
    tokenCount: 0,
    tokenSamples: [] as number[],
    hasRow: true,
    rowIds: ['a1'] as string[],
    isHidden: false,
  },
} as const

test('a row is hidden by default and shown after /agentrows show', async ($, on) => {
  // Beneath the mod: an in-memory store and the engine's row, which reports
  // whether it was asked to hide.
  const store = new Map<string, unknown>()
  on('store.get', (_, e) => ({ value: store.get(e.key) ?? null }))
  on('store.set', (_, e) => (store.set(e.key, e.value), { value: { isSet: true, version: 1 } }))
  on('ui.invalidate', () => ({ value: undefined }))
  on('ui.render', ($, e) => {
    const { Text } = $.ui.resolve(e)
    return <Text>{(e.props as { isHidden: boolean }).isHidden ? 'hidden' : 'shown'}</Text>
  })

  const before = await $.ui.mount({ ...ROW, surface: 'terminal' })
  expect((await before.find({ type: 'Text' }))?.text).toBe('hidden')
  await before.unmount()

  const { text } = await $.command.run({
    command: 'agentrows',
    args: 'show',
    origin: { kind: 'composer' },
    presentation: { isFullscreen: false, columns: 80 },
  })
  expect(text).toBe('Agent rows shown.')

  const after = await $.ui.mount({ ...ROW, surface: 'terminal' })
  expect((await after.find({ type: 'Text' }))?.text).toBe('shown')
  await after.unmount()
})
