# Sourced by every job. Helpers: need, out_dir, put. No setup step exists on the box.
export PATH=$HOME/.cargo/bin:$HOME/.local/bin:$PATH
set -uo pipefail
S3_PREFIX=${S3_PREFIX:?S3_PREFIX not set (run via cloud-run)}
CR_REGION=${CR_REGION:?CR_REGION not set (run via cloud-run)}
redact() { sed -E 's/[0-9]{12}/<acct>/g'; }

# need <tool>...: fail loud if any tool is absent.
need() {
  local t miss=0
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || { echo "MISSING: $t" >&2; miss=1; }
  done
  [ $miss -eq 0 ] || exit 127
}

# out_dir: scratch dir for this run's outputs.
out_dir() { mkdir -p "$HOME/out" && echo "$HOME/out"; }

# put <file> [name]: upload to this run's S3 prefix.
put() {
  need aws
  aws s3 cp "$1" "${S3_PREFIX}${2:-$(basename "$1")}" --region "$CR_REGION" --only-show-errors \
    && echo "uploaded ${S3_PREFIX}${2:-$(basename "$1")}"
}
