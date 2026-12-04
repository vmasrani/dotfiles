# Toolchain check: rust, uv, python, instance role, S3 write. FORCE_FAIL=1 exits 3 after the checks.
. ~/jobs/_lib.sh
need rustc cargo uv python3 git aws rg
echo "run=$RUN_ID nproc=$(nproc)"; uname -m
rustc --version; cargo --version; uv --version; python3 --version
echo "--- credentials on box"; ls ~/.aws 2>&1 | head -2; env | rg -c AWS_SECRET || echo "no AWS_SECRET in env"
aws sts get-caller-identity --query Arn --output text | redact
f=$(out_dir)/hello.txt; echo "hello from $RUN_ID" > "$f"; put "$f"
[ "${FORCE_FAIL:-0}" = 1 ] && { echo "FORCE_FAIL=1: failing on purpose"; exit 3; }
echo "toolchain-check OK"
