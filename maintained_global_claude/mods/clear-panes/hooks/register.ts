import type { Register } from 'claude-code'

// Every pane any plugin opens asks the surface to paint nothing under its body,
// so the terminal's own background (and tmux's styling) shows through.
export const register: Register = on => {
  on('ui.open', ($, e, next) => next({ ...e, backgroundColor: 'transparent' }))
}
