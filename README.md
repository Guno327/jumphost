# jumphost

NixOS config for the Nebula lighthouses / public entry points on OCI Always Free A1 VMs.

- Each host: Nebula lighthouse, HAProxy (80/443/853 → `server` at `100.100.0.3`), Traefik (game ports), dnsdist (DNS on Nebula, DoT fallback), Caddy ("backend down" page), `*.ghov.net` cert via ACME DNS-01.
- `ci.yml`: `nix flake check` on every push/PR; on `main` deploys with deploy-rs one host at a time and runs `tests/test-jumphost.fish` after each, stopping on failure. Weekly `flake.lock` update + deploy.
- `provision.yml`: installs NixOS on a fresh Ubuntu VM with nixos-anywhere and records its SSH host key in `keys/known_hosts`.

## Secrets

`.sops.yaml` encrypts to Gunnar's PGP key and the shared jumphost age key (private half in the `SOPS_AGE_KEY` repo secret; provisioning writes it to `/var/lib/sops-nix/key.txt`).

- `secrets/common.yaml`: `cloudflare_token` (Zone Read + DNS Write on `ghov.net`)
- `secrets/<host>.yaml`: `nebula_crt`, `nebula_key`

Repo secrets: `SOPS_AGE_KEY`, `DEPLOY_SSH_KEY`.

## Adding a host

1. Reserve a public IP in OCI and add the host to `hosts` in `flake.nix`.
2. Sign its Nebula cert (`jumphost-N`, `100.100.0.10N/16`) and put it in `secrets/jumphost-N.yaml`.
3. Push; CI checks it and skips deploying it until it is provisioned.
4. Launch an Ubuntu A1 VM on that IP with `cloud-init.yaml`.
5. `gh workflow run provision.yml -f host=jumphost-N`
6. Add the host as an NLB backend and to every Nebula client's lighthouse list.
