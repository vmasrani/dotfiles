export type Peek =
  | { status: 'empty' }
  | { status: 'loading'; number: number }
  | { status: 'error'; number: number; message: string }
  | {
      status: 'ready'
      number: number
      title: string
      state: string
      kind: 'issue' | 'PR'
      labels: string[]
      author: string
      url: string
      summary: string
    }

declare module 'claude-code' {
  interface PluginState {
    'issue-peek': { peek: Shaped<Peek> }
  }
}
