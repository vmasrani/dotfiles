# cloud-run: run any job on a fresh spot box (SkyPilot)

    cloud-run toolchain-check                      # box up, job runs, logs saved, box torn down
    cloud-run toolchain-check --env FORCE_FAIL=1   # exits 3, box still torn down
    cloud-run mybuild --workdir ~/src/x --env COMMIT=abc --cpus 32 --profile work --jobs-dir ~/my-jobs
    cloud-run ls | down <cr-name>|--all-ours | fetch <RUN_ID> <dir> | jobs | --help
    cloud-run <job> --keep                         # leave the box up (then: cloud-run down <name>)

Exit code = the job's. Each run has RUN_ID and an S3 prefix `s3://<bucket>/cloud-run/<RUN_ID>/` (printed at the end).
Spot only. No local keys go to the box; it uses the instance role from your profile.
Logs: `~/.local/state/cloud-run/runs/`. Without `--cpus` the profile's instance types are tried; `--cpus N` asks for N+ vCPU.

## Settings (never committed): `~/.config/cloud-run/<profile>.env`
Keys, all required (missing = loud error naming the key): `CR_BUCKET CR_IMAGE_ID CR_ROLE CR_REGION
CR_INSTANCE_TYPES` (comma list) `CR_CPUS`. `--profile NAME` picks the file; default is `default`.

## Add a job
Create `<jobs dir>/<name>.sh` in `--jobs-dir DIR` or `$CLOUD_RUN_JOBS` (searched before the built-ins).
Line 1 is `# one-line description` (shown by `cloud-run jobs`). Start with `. ~/jobs/_lib.sh`, then `need tool...`
(fails "MISSING: x"), `out_dir`, `put <file>`. Env comes from `--env K=V`; `--workdir DIR` lands in `~/sky_workdir`.
The box has only what the image has; there is no setup step.

## Mac vs Linux gotchas (jobs run on Linux)
stat -c %s (not -f %z) | /usr/bin/time -v (not -l) | sha256sum/md5sum (not shasum/md5) |
sed -i 'expr' (no '' arg) | fd is `fdfind` | `nproc`, `free` exist; `sysctl`, `vm_stat` do not.
