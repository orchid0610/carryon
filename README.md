# carryon

Back up a dev environment on one machine, restore it on another.
One bash script, runs on Linux and macOS (stock bash 3.2+, only needs `tar`).

## Backup (old machine)

```bash
chmod +x carryon.sh
./carryon.sh backup
```

It shows a checklist — pick by number, or `all`:

| Item | What it takes |
|---|---|
| `ssh` | `~/.ssh` (keys + config) |
| `dotfiles` | `.zshrc`, `.gitconfig`, etc., plus `~/scripts` and `~/bin` |
| `envs` | every `.env` under `$HOME` (skips `node_modules`, `vendor`, caches), paths preserved |
| `nginx` | nginx site configs, `/etc/hosts`, crontab |
| `db` | `mysqldump --all-databases` (skips cleanly if it fails) |
| `editor` | VS Code extension list |

Output is one file, `carryon-YYYYMMDD-HHMMSS.tar.gz`, containing a
`manifest.json` (source OS/user/home, date, items) and the payload.

Non-interactive:

```bash
./carryon.sh backup --only ssh,dotfiles,envs --yes --output backup.tar.gz
```

## Restore (new machine)

```bash
./carryon.sh restore carryon-20261202-120000.tar.gz
```

- Shows what's in the archive and lets you pick what to restore.
- Existing files are copied to `<name>.carryon-bak-<timestamp>` before overwriting.
- SSH permissions are fixed automatically (`700` dir, `600` private keys);
  on macOS keys are also added to the Keychain.
- `.env` files go back to their project if that folder already exists
  (clone your projects from git first). If a project isn't cloned yet, its
  `.env` lands in `~/carryon-unplaced/envs/` with its path preserved.
- nginx configs can't run cross-OS, so they're saved to
  `~/carryon-nginx-reference/` and the domain → project mapping is printed
  so you can recreate the sites in Herd/Valet or Homebrew nginx.
- DB import is never automatic: it asks, or use `--import-db`.
- VS Code extensions: asks, then installs them if the `code` CLI exists.

## Inspect an archive

```bash
./carryon.sh list carryon-20261202-120000.tar.gz
```

## Notes

- The archive contains private keys and `.env` files in plain form.
  Treat the file like a key: carry it on a USB stick or your own cloud
  drive, and delete it once the new machine is verified.
- Test restore in a scratch account / VM first if you're unsure.
