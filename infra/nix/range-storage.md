# Range worker storage

The worker and builder use the same private home, runtime directory and
Podman configuration. Keep them together. The runner uses a different user,
home and subordinate ID allocation. Run worker Podman commands as the worker
user. Rootful Podman on the single host manages Supabase.

For private challenges, follow the [fixture build](../../cyber-range/tests/challenges/entrypoint.sh)
and [Containerfile](../../cyber-range/tests/challenges/Containerfile).
Pin the base by digest, enable `podman build --layers`, copy reusable code
and assets first, and add only the generation marker and private output in
the final copy. Label the result with `io.ainigma.generation` and return
the local ID directly. Never pass answers in build arguments, push the
cache or export a tarball between colocated workers.

## Preflight

Verify encryption at rest for the system disk and backups with the provider
or the guest's block-device mapping. A filesystem label alone proves nothing
about encryption. Stop if encryption is uncertain. Check `lsblk -f`,
`findmnt -T /var/lib`, `findmnt -T /nix/store`, `df -h` and `df -i`. Require
persistent local storage compatible with rootless overlay, numeric subordinate
owners, hard links and extended attributes. Use ext4 or a compatible XFS
filesystem with `ftype=1`. Check the Cinder volume separately with
`findmnt --mountpoint /var/lib/ainigma`.

Size the system disk for the store and retained intermediates, runner images,
peak build scratch, eight simultaneous remapped sandboxes and Nix upgrades.
The [host](hosts/ainigma-range.nix) keeps the existing 15 GiB deployment
minimum in `ainigma.challengeWorkers.minFreeGiB`. Budget at least that much
**plus** `totalSandboxStorageGiB` (16 GiB here) after the copy and allow extra
space for build peaks. Measure the old store with
`sudo du -sx --block-size=1 /var/lib/ainigma/worker`. Check free inodes too.

## Offline migration

1. Record the current system generation, Git HEAD, published SHAs, worker UID,
   group and subuid/subgid ranges. Run the verification below for a baseline.
   Follow [updates and recovery](README.md#updates-and-recovery) for backups
   and pausing both deployment timers. Also stop `ainigma-podman-prune.timer`
   and wait for any active prune. Keep the platform and Podman versions
   compatible across the copy.
2. Close external access and drain queued and active evaluations, builds and
   cleanup work. Stop `ainigma-range.path`, Caddy and the drained runner to
   prevent new submissions and leases. Run [range-idle.sql](scripts/range-idle.sql)
   with `psql -Xw -1 -v ON_ERROR_STOP=1` on the primary over the protected
   admin connection. Require the final result to be true. Never clear a
   deployment's maintenance marker. Stop `ainigma-range.target` and check
   the worker, builder and ingress are inactive. Leave Supabase mounted.
3. Use `systemctl show -p Environment ainigma-sandbox-worker` before and after
   switching. Set `conf` to the displayed `CONTAINERS_CONF` path and `storage`
   to the `CONTAINERS_STORAGE_CONF` path. Unset `storage` only for older units
   without that setting. Keep the inventory private.

   ```bash
   home=/var/lib/ainigma-sandbox-worker
   old=/var/lib/ainigma/worker
   worker_podman() {
     sudo -u ainigma-sandbox-worker env -i HOME="$home" \
       XDG_RUNTIME_DIR=/run/ainigma-sandbox-worker CONTAINERS_CONF="${conf:?}" \
       ${storage:+CONTAINERS_STORAGE_CONF="$storage"} \
       PATH=/run/wrappers/bin:/run/current-system/sw/bin podman --remote=false "$@"
   }
   worker_podman info --format '{{.Host.Security.Rootless}} {{.Store.GraphRoot}} {{.Store.GraphDriverName}}'
   worker_podman ps --all --external
   worker_podman images --all --no-trunc --digests
   ```

   Require rootless overlay at `$home/.local/share/containers/storage`. Resolve any remaining
   containers or build mounts through the owning worker. Record the full image
   IDs and labels. Run `worker_podman system migrate` to end the pause process.
   Check for remaining processes and mounts with `ps` and `findmnt`. Do not
   invoke Podman again until the switch. Confirm the bind source is exactly
   `$old`, then use a normal `sudo umount "$home"`. Stop on any busy mount.
4. Verify the exposed directory is local, unmounted and contains no live
   state. As root copy the whole old home into a fresh staging directory
   on that same local filesystem. Preserve numeric owners, ACLs, hard links,
   sparse files, modes and xattrs. Require a clean checksum comparison.
   Run the following in the same shell with `rsync` available, stopping on
   any error or unexpected output from the dry run.

   ```bash
   stage=$(sudo mktemp -d /var/lib/ainigma-worker-copy.XXXXXXXX) || exit 1
   sudo rsync -aHAXSx --numeric-ids "$old/" "$stage/home/"
   sudo rsync -aHAXSx --numeric-ids --dry-run --checksum --itemize-changes "$old/" "$stage/home/"
   ```

   Recheck free space and ownership. Preserve the exposed mountpoint directory
   with `sudo mv -T "$home" "$stage/underlay"`, then install the verified copy
   with `sudo mv -T "$stage/home" "$home"`. Sync the destination filesystem
   with `sudo sync -f "$home"`. Retain the Cinder original. Never
   recursively chown a Podman store or merge two stores.
5. [Activate the reviewed system](README.md#switch-an-existing-nixos-vps).
   Keep external access closed and deployment timers paused through the switch.
   Verify the worker path is on the system disk and is no longer a mountpoint.
   Start `ainigma-range.path`, check all [service readiness](README.md#run-an-evaluation)
   and complete verification before reopening admission and resuming timers.

## Verification and rollback

- Compare worker graph root, driver, image IDs, generation labels, owners and
  [database references](#cache-maintenance) with the baseline. Verify the
  catalog and a previously published commit. In the console's effective limits
  check Podman creation (90 s), commands (30 s), images (300 s) and readiness
  (30 s) against [execution-policy.json](../../cyber-range/client/src/execution-policy.json).
  The remaining trial deadline still bounds creation.
- Repeat the same task and revision on both disks. Record request-to-ready,
  build and Podman create/start times from reports, journals and Podman events
  for the first run, warm repeats and two concurrent trials. Capture
  `worker_podman system df -v` and allocated bytes before and after each.
  Verify `overlay.mount_program` uses `fuse-overlayfs`. Check that the two
  live containers' UID and GID maps are disjoint and exclude the worker.
  Compare `.RootFS.Layers` across generations. Only the private final layer
  should differ. Check the separate internal networks, read-only roots,
  dropped capabilities, no-new-privileges and task-specific CPU and memory
  ceilings with container inspect. Confirm cleanup removes both overlays.
- Recheck image IDs and the runner readiness marker after service restarts,
  a controlled reboot and a manual `sudo systemctl start ainigma-podman-prune.service`.
  Check its journal and confirm the worker still resolves required images.
  Keep admission closed if any required
  image is absent. Restore the exact store from a matching encrypted offline
  backup. A Git commit alone cannot restore a committed local image ID.
- To roll back, drain and stop the same units and rootless session. Preserve
  local state. Before mounting the original tree verify it still contains
  every required image. If new builds ran, retain both copies and stage a
  consistent offline copy of the newer store on Cinder first. Restore the
  previous NixOS generation and verify its original bind mount **before**
  restarting services. Recheck readiness and references. Keep both copies
  until verification and rollback rehearsal succeed. Do not rewind the
  database, replace credentials or republish releases.

## Cache maintenance

The existing timer takes an exclusive lock on the builder work directory.
It skips active builds. Manual builds in that store must hold a shared
`flock` on the same directory throughout. The Range retains dangling images
and unused worker-labelled networks for `podmanCacheRetentionHours` (168 h)
based on Podman creation timestamps. Reproducibly backdated images can already
be eligible. The worker owns sandbox teardown. A failed free-space check
on a timer run, including a skipped prune, signals the operator to recover
capacity. Monitor the unit and free space between runs. This check imposes
no hard quota.

Generation-labelled images are excluded even when untagged and unused.
During drained maintenance run the read-only [image inventory](scripts/range-images.sql)
against the primary with `psql -Xw -qAt -v ON_ERROR_STOP=1` over the same
admin connection. Keep credentials away from the Podman user. Verify every
`keep` row against the full image ID and `io.ainigma.generation` label.
Only a closed managed membership without outstanding work or another
reference qualifies for retirement. Review `retire` rows against the current
backup and rollback needs. For each approved row in the same maintenance
window set `generation` and `digest` from its first two columns and run

```bash
[[ $digest =~ ^[0-9a-f]{64}$ ]] &&
  [[ $(worker_podman image inspect --format '{{.Id}} {{index .Labels "io.ainigma.generation"}}' "$digest") == "$digest $generation" ]] &&
  worker_podman image rm --no-prune "$digest"
```

A previously retired image may already be absent. Investigate unknown or
mismatched images separately. Never force removal, delete database records
or use an unrestricted system prune. End an offline Podman session again
before starting the worker.
