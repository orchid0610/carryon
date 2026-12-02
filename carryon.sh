#!/usr/bin/env bash
# carryon — back up your dev environment on one machine, restore it on another.
# Works on Linux and macOS, with stock bash (3.2+) and no dependencies beyond tar.
#
# Usage:
#   ./carryon.sh backup  [--only ssh,envs,...] [--yes] [--output file.tar.gz]
#   ./carryon.sh restore <file.tar.gz> [--only ssh,envs,...] [--yes] [--import-db]
#   ./carryon.sh list    <file.tar.gz>
#
# Items: ssh, dotfiles, envs, nginx, db, editor
set -u

VERSION="0.1.1"
ALL_ITEMS="ssh dotfiles envs nginx db editor"

OS="$(uname -s)"            # Linux | Darwin
ARCH="$(uname -m)"
NOW="$(date +%Y%m%d-%H%M%S)"

say()  { printf '%s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

# ---------- selection helpers ----------

# contains <list> <item>
in_list() {
  case " $1 " in *" $2 "*) return 0 ;; *) return 1 ;; esac
}

# csv_to_list "ssh,envs" -> "ssh envs"
csv_to_list() { printf '%s' "$1" | tr ',' ' '; }

# choose_items <available-space-list> <only-csv-or-empty> <yes-flag>
# Prints the final selection (space separated) on stdout; UI goes to stderr.
choose_items() {
  avail="$1"; only="$2"; yes="$3"
  if [ -n "$only" ]; then csv_to_list "$only"; return; fi
  if [ "$yes" = "1" ]; then printf '%s' "$avail"; return; fi

  say "Select what to include (e.g. 1 3 5, or 'all'):" >&2
  i=1
  for item in $avail; do
    printf '  %d) %s  %s\n' "$i" "$item" "$(item_desc "$item")" >&2
    i=$((i+1))
  done
  printf '> ' >&2
  read -r choice || choice=""
  if [ "$choice" = "all" ] || [ -z "$choice" ]; then printf '%s' "$avail"; return; fi
  out=""
  for n in $choice; do
    i=1
    for item in $avail; do
      if [ "$n" = "$i" ]; then out="$out $item"; fi
      i=$((i+1))
    done
  done
  printf '%s' "$out" | sed 's/^ //'
}

item_desc() {
  case "$1" in
    ssh)      printf '(~/.ssh keys + config)' ;;
    dotfiles) printf '(.zshrc, .gitconfig, ~/scripts, ~/bin)' ;;
    envs)     printf '(.env files from all projects under $HOME)' ;;
    nginx)    printf '(nginx site configs, /etc/hosts, crontab)' ;;
    db)       printf '(mysqldump of all local databases)' ;;
    editor)   printf '(VS Code extension list)' ;;
    *)        printf '' ;;
  esac
}

# copy_file_preserving <src> <destroot>
# Copies src to destroot/<src relative to $HOME when possible, else basename>
copy_rel() {
  src="$1"; destroot="$2"
  case "$src" in
    "$HOME"/*) rel="${src#$HOME/}" ;;
    /*)        rel="$(basename "$src")" ;;
    *)         rel="$src" ;;
  esac
  mkdir -p "$destroot/$(dirname "$rel")"
  cp -p "$src" "$destroot/$rel"
}

dir_size() { du -sh "$1" 2>/dev/null | awk '{print $1}'; }

# ---------- backup ----------

do_backup() {
  only=""; yes=0; output=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --only)   only="$2"; shift 2 ;;
      --yes)    yes=1; shift ;;
      --output) output="$2"; shift 2 ;;
      *) die "unknown backup option: $1" ;;
    esac
  done
  [ -n "$output" ] || output="carryon-$NOW.tar.gz"

  say "carryon $VERSION — backup"
  say "Source: $OS/$ARCH  user: ${USER:-$(whoami)}  home: $HOME"
  selected="$(choose_items "$ALL_ITEMS" "$only" "$yes")"
  [ -n "$selected" ] || die "nothing selected"
  say "Backing up: $selected"

  stage="$(mktemp -d)"
  payload="$stage/payload"
  FAILED=""
  mkdir -p "$payload"
  trap 'rm -rf "$stage"' EXIT INT TERM

  for item in $selected; do
    case "$item" in
      ssh)
        if [ -d "$HOME/.ssh" ]; then
          mkdir -p "$payload/ssh"
          cp -R "$HOME/.ssh/." "$payload/ssh/"
          info "ssh: copied ~/.ssh ($(dir_size "$payload/ssh"))"
        else warn "ssh: no ~/.ssh found, skipped"; fi
        ;;
      dotfiles)
        mkdir -p "$payload/dotfiles"
        for f in .zshrc .bashrc .bash_profile .profile .gitconfig .zprofile; do
          [ -f "$HOME/$f" ] && cp -p "$HOME/$f" "$payload/dotfiles/"
        done
        for d in scripts bin; do
          [ -d "$HOME/$d" ] && cp -R "$HOME/$d" "$payload/dotfiles/"
        done
        info "dotfiles: copied"
        ;;
      envs)
        mkdir -p "$payload/envs"
        count=0
        # Find .env files under $HOME, skipping heavy/irrelevant dirs.
        find "$HOME" \
          \( -type d \( -name node_modules -o -name vendor -o -name .cache \
             -o -name .local -o -name .config -o -name .ssh -o -name .gnupg \) -prune \) \
          -o \( -type f -name ".env" -print \) 2>/dev/null |
        while IFS= read -r f; do
          copy_rel "$f" "$payload/envs"
        done
        count="$(find "$payload/envs" -type f -name '.env' 2>/dev/null | wc -l | tr -d ' ')"
        info "envs: $count .env file(s)"
        ;;
      nginx)
        mkdir -p "$payload/nginx"
        if [ -d /etc/nginx/sites-available ]; then
          cp -R /etc/nginx/sites-available "$payload/nginx/" 2>/dev/null \
            || sudo cp -R /etc/nginx/sites-available "$payload/nginx/"
        elif [ -d /etc/nginx/conf.d ]; then
          cp -R /etc/nginx/conf.d "$payload/nginx/" 2>/dev/null || true
        elif [ -f /opt/homebrew/etc/nginx/nginx.conf ] || [ -f /usr/local/etc/nginx/nginx.conf ]; then
          info "nginx: macOS/Homebrew nginx — configs are per-site, copy manually if needed"
        else
          warn "nginx: no site configs found"
        fi
        cp /etc/hosts "$payload/nginx/hosts.txt" 2>/dev/null || true
        crontab -l > "$payload/nginx/crontab.txt" 2>/dev/null || true
        info "nginx: copied configs + hosts + crontab (where present)"
        ;;
      db)
        mkdir -p "$payload/db"
        dumpcmd=""
        if have mysqldump; then dumpcmd="mysqldump"
        elif have mariadb-dump; then dumpcmd="mariadb-dump"; fi
        if [ -n "$dumpcmd" ]; then
          sqlout="$payload/db/all-db.sql"
          dblog="$stage/mysqldump.log"
          dumped=0
          # 1) No password — Ubuntu/Debian MySQL & MariaDB root often uses
          #    unix-socket auth, where -p actually BREAKS the login.
          if "$dumpcmd" -u root --all-databases > "$sqlout" 2>>"$dblog" && [ -s "$sqlout" ]; then
            dumped=1; info "db: dumped via socket auth, no password ($(dir_size "$sqlout"))"
          # 2) Password auth — only when we have a terminal to prompt on.
          elif [ -t 0 ]; then
            say "  db: socket auth failed, trying password auth..."
            if "$dumpcmd" -u root -p --all-databases > "$sqlout" 2>>"$dblog" && [ -s "$sqlout" ]; then
              dumped=1; info "db: dumped via password auth ($(dir_size "$sqlout"))"
            # 3) sudo — socket auth as the root OS user.
            elif have sudo; then
              say "  db: trying via sudo (socket auth as root)..."
              if sudo "$dumpcmd" -u root --all-databases > "$sqlout" 2>>"$dblog" && [ -s "$sqlout" ]; then
                dumped=1; info "db: dumped via sudo ($(dir_size "$sqlout"))"
              fi
            fi
          elif have sudo && sudo -n "$dumpcmd" -u root --all-databases > "$sqlout" 2>>"$dblog" && [ -s "$sqlout" ]; then
            dumped=1; info "db: dumped via sudo ($(dir_size "$sqlout"))"
          fi
          if [ "$dumped" != "1" ]; then
            rm -rf "$payload/db"
            FAILED="$FAILED db"
            warn "db: ALL dump attempts failed — db is NOT in this backup. Real error was:"
            sed 's/^/    /' "$dblog" >&2 2>/dev/null || true
            warn "db: check the server is running, e.g.  systemctl status mysql  (or mariadb)"
          fi
        else
          FAILED="$FAILED db"
          warn "db: mysqldump / mariadb-dump not found — db is NOT in this backup"
        fi
        ;;
      editor)
        mkdir -p "$payload/editor"
        if have code; then
          code --list-extensions > "$payload/editor/vscode-extensions.txt" 2>/dev/null || true
          info "editor: VS Code extensions listed"
        else warn "editor: 'code' CLI not found, skipped"; fi
        ;;
    esac
  done

  # Drop anything that failed from the manifest, so `list` never claims
  # an item is backed up when it isn't.
  if [ -n "$FAILED" ]; then
    effective=""
    for item in $selected; do
      in_list "$FAILED" "$item" || effective="$effective $item"
    done
    selected="$(printf '%s' "$effective" | sed 's/^ //')"
  fi

  # manifest.json (human + machine readable) and items.txt (restore logic)
  items_json="$(printf '%s' "$selected" | sed 's/[^ ]*/"&"/g; s/ /, /g')"
  cat > "$stage/manifest.json" <<EOF
{
  "tool": "carryon",
  "version": "$VERSION",
  "created_at": "$(date '+%Y-%m-%d %H:%M:%S %z')",
  "source_os": "$OS",
  "source_arch": "$ARCH",
  "source_user": "${USER:-$(whoami)}",
  "source_home": "$HOME",
  "items": [$items_json]
}
EOF
  printf '%s\n' "$selected" > "$stage/items.txt"

  tar -czf "$output" -C "$stage" manifest.json items.txt payload
  say ""
  if [ -n "$FAILED" ]; then
    warn "WARNING: these items FAILED and are NOT in the archive:$FAILED"
    warn "Fix the error above and run backup again for those items, e.g.: ./carryon.sh backup --only db"
  fi
  say "Done: $output ($(dir_size "$output"))"
  say "Carry that one file to the new machine, then run:"
  say "  ./carryon.sh restore $output"
}

# ---------- restore ----------

# backup_existing <path> — moves an existing file/dir to <path>.carryon-bak-<ts>
backup_existing() {
  [ -e "$1" ] && cp -R "$1" "$1.carryon-bak-$NOW" && info "existing $(basename "$1") backed up to $1.carryon-bak-$NOW"
  return 0
}

do_list() {
  archive="$1"
  [ -f "$archive" ] || die "no such file: $archive"
  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT INT TERM
  tar -xzf "$archive" -C "$tmp" || die "could not read archive"
  say "Created: $(grep created_at "$tmp/manifest.json" | cut -d'"' -f4)"
  say "From:    $(grep source_os "$tmp/manifest.json" | cut -d'"' -f4)  home: $(grep source_home "$tmp/manifest.json" | cut -d'"' -f4)"
  say "Items:   $(cat "$tmp/items.txt")"
  say "Files:"
  ( cd "$tmp/payload" && find . -type f | sed 's/^/  /' )
}

do_restore() {
  archive=""; only=""; yes=0; import_db=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --only)      only="$2"; shift 2 ;;
      --yes)       yes=1; shift ;;
      --import-db) import_db=1; shift ;;
      -*)          die "unknown restore option: $1" ;;
      *)           archive="$1"; shift ;;
    esac
  done
  [ -n "$archive" ] || die "usage: restore <file.tar.gz>"
  [ -f "$archive" ] || die "no such file: $archive"

  tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT INT TERM
  tar -xzf "$archive" -C "$tmp" || die "could not read archive"
  [ -f "$tmp/items.txt" ] || die "not a carryon archive (no items.txt)"
  payload="$tmp/payload"
  avail="$(cat "$tmp/items.txt")"

  say "carryon $VERSION — restore"
  say "Archive from: $(grep source_os "$tmp/manifest.json" | cut -d'"' -f4)  home: $(grep source_home "$tmp/manifest.json" | cut -d'"' -f4)"
  say "Restoring to: $OS  home: $HOME"
  selected="$(choose_items "$avail" "$only" "$yes")"
  [ -n "$selected" ] || die "nothing selected"
  say "Restoring: $selected"

  for item in $selected; do
    case "$item" in
      ssh)
        src="$payload/ssh"
        if [ -d "$src" ]; then
          backup_existing "$HOME/.ssh"
          mkdir -p "$HOME/.ssh"
          cp -R "$src/." "$HOME/.ssh/"
          chmod 700 "$HOME/.ssh"
          find "$HOME/.ssh" -type f ! -name "*.pub" ! -name "known_hosts" ! -name "config" -exec chmod 600 {} \; 2>/dev/null
          find "$HOME/.ssh" -type f \( -name "*.pub" -o -name "known_hosts" -o -name "config" \) -exec chmod 644 {} \; 2>/dev/null
          if [ "$OS" = "Darwin" ]; then
            for k in "$HOME/.ssh"/id_*; do
              case "$k" in *.pub) ;; *) [ -f "$k" ] && ssh-add --apple-use-keychain "$k" 2>/dev/null || true ;; esac
            done
          fi
          info "ssh: restored to ~/.ssh (permissions fixed)"
        fi
        ;;
      dotfiles)
        src="$payload/dotfiles"
        if [ -d "$src" ]; then
          for f in "$src"/.zshrc "$src"/.bashrc "$src"/.bash_profile "$src"/.profile "$src"/.gitconfig "$src"/.zprofile; do
            [ -f "$f" ] || continue
            base="$(basename "$f")"
            backup_existing "$HOME/$base"
            cp -p "$f" "$HOME/$base"
            info "dotfiles: restored $base"
          done
          for d in scripts bin; do
            if [ -d "$src/$d" ]; then
              mkdir -p "$HOME/$d"
              cp -R "$src/$d/." "$HOME/$d/"
              info "dotfiles: merged ~/$d"
            fi
          done
        fi
        ;;
      envs)
        src="$payload/envs"
        unplaced="$HOME/carryon-unplaced/envs"
        placed=0; skipped=0
        if [ -d "$src" ]; then
          find "$src" -type f -name ".env" 2>/dev/null |
          while IFS= read -r f; do
            rel="${f#$src/}"
            dest="$HOME/$rel"
            if [ -d "$(dirname "$dest")" ]; then
              [ -f "$dest" ] && cp -p "$dest" "$dest.carryon-bak-$NOW"
              cp -p "$f" "$dest"
              printf 'placed: %s\n' "$rel"
            else
              mkdir -p "$unplaced/$(dirname "$rel")"
              cp -p "$f" "$unplaced/$rel"
              printf 'unplaced (project not cloned yet): %s -> %s\n' "$rel" "$unplaced/$rel"
            fi
          done
          info "envs: done. Anything unplaced is in ~/carryon-unplaced/envs — clone that project, then copy its .env in."
        fi
        ;;
      nginx)
        src="$payload/nginx"
        if [ -d "$src" ]; then
          dest="$HOME/carryon-nginx-reference"
          mkdir -p "$dest"
          cp -R "$src/." "$dest/"
          info "nginx: Linux configs can't run as-is here — saved as reference in ~/carryon-nginx-reference"
          if [ -d "$src/sites-available" ]; then
            say "  Your domain -> project mapping was:"
            grep -h -E "server_name|^[[:space:]]*root" "$src/sites-available/"* 2>/dev/null | sed 's/^/    /' || true
            say "  Recreate these as sites in Laravel Herd/Valet (or Homebrew nginx) on this machine."
          fi
          [ -f "$src/crontab.txt" ] && [ -s "$src/crontab.txt" ] && info "crontab from old machine is in ~/carryon-nginx-reference/crontab.txt (not auto-installed)"
        fi
        ;;
      db)
        sql="$payload/db/all-db.sql"
        if [ -f "$sql" ]; then
          if [ "$import_db" = "1" ] || { [ "$yes" != "1" ] && printf '  Import all-db.sql into local MySQL now? [y/N] ' >&2 && read -r ans && [ "$ans" = "y" ]; }; then
            if have mysql; then
              mysql -u root -p < "$sql" && info "db: imported" || warn "db: import failed"
            else warn "db: mysql client not found — SQL kept for manual import: $sql (extract the archive to keep it)"; fi
          else
            info "db: skipped import. The dump is inside the archive at payload/db/all-db.sql"
          fi
        fi
        ;;
      editor)
        list="$payload/editor/vscode-extensions.txt"
        if [ -f "$list" ] && [ -s "$list" ]; then
          if have code; then
            if [ "$yes" = "1" ]; then ans=y; else printf '  Install the %s VS Code extensions from the old machine? [y/N] ' "$(wc -l < "$list" | tr -d ' ')" >&2; read -r ans || ans=""; fi
            if [ "$ans" = "y" ]; then
              while IFS= read -r ext; do [ -n "$ext" ] && code --install-extension "$ext" >/dev/null 2>&1; done < "$list"
              info "editor: extensions installed"
            else info "editor: skipped (list is in the archive at payload/editor/)"; fi
          else info "editor: 'code' CLI not found — extension list is in the archive at payload/editor/vscode-extensions.txt"; fi
        fi
        ;;
    esac
  done

  say ""
  say "Restore finished. Suggested checks:"
  in_list "$selected" ssh  && say "  ssh -T git@github.com"
  in_list "$selected" envs && say "  open a project, confirm its .env is in place, run: php artisan about"
  say "  restart your terminal so dotfiles take effect"
}

# ---------- main ----------

cmd="${1:-}"; [ $# -gt 0 ] && shift || true
case "$cmd" in
  backup)  do_backup "$@" ;;
  restore) do_restore "$@" ;;
  list)    [ $# -ge 1 ] || die "usage: list <file.tar.gz>"; do_list "$1" ;;
  -h|--help|help|"")
    say "carryon $VERSION — back up a dev environment, restore it on another machine (Linux/macOS)"
    say ""
    say "  ./carryon.sh backup  [--only ssh,envs,dotfiles,nginx,db,editor] [--yes] [--output file]"
    say "  ./carryon.sh restore <file.tar.gz> [--only ...] [--yes] [--import-db]"
    say "  ./carryon.sh list    <file.tar.gz>"
    ;;
  *) die "unknown command: $cmd (try: backup | restore | list)" ;;
esac
