#!/usr/bin/env bash
# ==============================================================================
#  PDM WordPress Malware Cleanup (Kinsta / WP-CLI) - v2
# ------------------------------------------------------------------------------
#  HOW TO RUN (from your Kinsta SSH session):
#    sed -i 's/\r$//' ~/pdm-cleanup.sh && chmod +x ~/pdm-cleanup.sh && cd ~/public && ~/pdm-cleanup.sh
#
#  - Every fix asks first (y = do it, anything else = skip), unless you pick
#    Express mode, which auto-fixes CONFIRMED malware and only asks about
#    judgement calls.
#  - Nothing is deleted without a copy being saved to the quarantine folder.
#  - A full record is written to ~/cleanup_backups_<date>/CLEANUP_REPORT.txt:
#    files removed, files edited, database changes, and things to check by hand.
# ==============================================================================

set -u

if ! wp core is-installed 2>/dev/null; then
    echo "❌ Error: WordPress installation not found in current directory."
    echo "Please cd into your site's public root (e.g., cd ~/public) and run again."
    exit 1
fi

# ------------------------------------------------------------------------------
# Look & feel
# ------------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

TOTAL_STEPS=10
AUTO_MODE=0
RUN_COMPLETE=0

step() {
    echo
    echo -e "${BLUE}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}${BOLD} STEP $1 of $TOTAL_STEPS  ·  $2${NC}"
    [ -n "${3:-}" ] && echo -e " ${DIM}$3${NC}"
    echo -e "${BLUE}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
}
sub()  { echo -e "\n  ${BOLD}$*${NC}"; }
ok()   { echo -e "  ${GREEN}✔${NC} $*"; }
warn() { echo -e "  ${YELLOW}⚠${NC}  ${YELLOW}$*${NC}"; }
bad()  { echo -e "  ${RED}✖ $*${NC}"; }
info() { echo -e "  ${DIM}$*${NC}"; }
done_msg() { echo -e "  ${GREEN}✔ Done:${NC} $*"; }
working() { echo -e "  ${DIM}⏳ $*${NC}"; }

# Print a list, indented, capped so the screen stays readable.
show_list() {
    local list="$1" max="${2:-15}" n
    n=$(printf '%s\n' "$list" | grep -c . || true)
    printf '%s\n' "$list" | grep . | head -n "$max" | sed 's/^/      • /'
    if [ "$n" -gt "$max" ]; then
        echo -e "      ${DIM}…and $((n - max)) more (full list in the report)${NC}"
    fi
}

# ask "Question?" [high]  -> returns 0 for yes.
# "high" = confirmed malware; Express mode answers yes automatically.
ask() {
    local q="$1" level="${2:-normal}" r=""
    if [ "$AUTO_MODE" = "1" ] && [ "$level" = "high" ]; then
        echo -e "  ${CYAN}➜${NC} $q ${DIM}[Express mode: yes]${NC}"
        return 0
    fi
    printf "  ${CYAN}➜${NC} ${BOLD}%s${NC} [y/N]: " "$q"
    read -r -n 1 r < /dev/tty || true
    echo
    [[ "$r" =~ ^[Yy]$ ]]
}

# ------------------------------------------------------------------------------
# Backup folder & report logging
# ------------------------------------------------------------------------------
PREFIX=$(wp db prefix)
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_DIR="$HOME/cleanup_backups_$TIMESTAMP"
QUAR_DIR="$BACKUP_DIR/quarantine"
REPORT="$BACKUP_DIR/CLEANUP_REPORT.txt"
mkdir -p "$BACKUP_DIR"
LOG_REMOVED="$BACKUP_DIR/.log_removed"
LOG_EDITED="$BACKUP_DIR/.log_edited"
LOG_DB="$BACKUP_DIR/.log_db"
LOG_REVIEW="$BACKUP_DIR/.log_review"
touch "$LOG_REMOVED" "$LOG_EDITED" "$LOG_DB" "$LOG_REVIEW"

log_removed() { printf '%s\t%s\t%s\n' "$(date '+%H:%M:%S')" "${1#./}" "$2" >> "$LOG_REMOVED"; }
log_edited()  { printf '%s\t%s\t%s\n' "$(date '+%H:%M:%S')" "${1#./}" "$2" >> "$LOG_EDITED"; }
log_db()      { printf '%s\t%s\t%s\n' "$(date '+%H:%M:%S')" "$1" "${2:-}" >> "$LOG_DB"; }
log_review()  { printf '%s\t%s\t%s\n' "$(date '+%H:%M:%S')" "${1#./}" "$2" >> "$LOG_REVIEW"; }
log_review_list() { # log_review_list "multi-line list" "reason"
    local item
    while IFS= read -r item; do [ -n "$item" ] && log_review "$item" "$2"; done <<< "$1"
}

SITE_URL=$(wp db query "SELECT option_value FROM ${PREFIX}options WHERE option_name='home';" --skip-column-names 2>/dev/null | head -1)
WP_VERSION_STR=$(grep -oE "wp_version = '[^']+'" wp-includes/version.php 2>/dev/null | cut -d"'" -f2)

write_section() { # file title empty-text
    local f="$1" title="$2" empty="$3" n
    n=$(grep -c . "$f" 2>/dev/null || true)
    {
        echo
        echo "=============================================================================="
        echo " $title  ($n)"
        echo "=============================================================================="
        if [ "$n" -eq 0 ]; then
            echo "  $empty"
        else
            while IFS=$'\t' read -r t what why; do
                echo "  [$t] $what"
                [ -n "$why" ] && echo "          ↳ $why"
            done < "$f"
        fi
    } >> "$REPORT"
}

finalize_report() {
    local n_rm n_ed n_db n_rv status
    n_rm=$(grep -c . "$LOG_REMOVED" || true); n_ed=$(grep -c . "$LOG_EDITED" || true)
    n_db=$(grep -c . "$LOG_DB" || true);      n_rv=$(grep -c . "$LOG_REVIEW" || true)
    status="Completed"; [ "$RUN_COMPLETE" = "1" ] || status="INTERRUPTED (partial results)"
    {
        echo "PDM WORDPRESS MALWARE CLEANUP REPORT"
        echo "------------------------------------------------------------------------------"
        echo " Site:        ${SITE_URL:-unknown}"
        echo " Path:        $(pwd)"
        echo " WordPress:   ${WP_VERSION_STR:-unknown}"
        echo " Run date:    $(date '+%Y-%m-%d %H:%M:%S %Z')"
        echo " Mode:        $([ "$AUTO_MODE" = "1" ] && echo Express || echo Guided)"
        echo " Status:      $status"
        echo " Backup:      $BACKUP_DIR  (pre_clean_db.sql, wp-config.php.bak)"
        echo " Quarantine:  $QUAR_DIR  (copies of everything removed)"
        echo
        echo " SUMMARY:  $n_rm removed  ·  $n_ed edited  ·  $n_db database changes  ·  $n_rv to review"
    } > "$REPORT"
    write_section "$LOG_REMOVED" "1. FILES / FOLDERS REMOVED (copies kept in quarantine/)" "Nothing was removed."
    write_section "$LOG_EDITED"  "2. FILES EDITED (originals kept in quarantine/edited_originals/)" "No files were edited."
    write_section "$LOG_DB"      "3. DATABASE CHANGES (full pre-clean dump: pre_clean_db.sql)" "No database changes."
    write_section "$LOG_REVIEW"  "4. SUSPICIOUS / CHECK MANUALLY (found but NOT changed)" "Nothing flagged for manual review."
    {
        echo
        echo "=============================================================================="
        echo " 5. MANUAL FOLLOW-UPS (the script cannot do these)"
        echo "=============================================================================="
        echo "  [ ] MyKinsta > Tools > Restart PHP (clears OPcache so removed malware stops running from memory)"
        echo "  [ ] Change the database password in MyKinsta"
        echo "  [ ] Rotate any API keys / tokens defined in wp-config.php (backdoors can read it)"
        echo "  [ ] Change SFTP/SSH passwords and review MyKinsta user access"
        echo "  [ ] Work through section 4 above"
        echo "  [ ] Delete this backup folder once the site is confirmed clean"
        echo "      (pre_clean_db.sql and quarantine/ contain the malware as inert data)"
    } >> "$REPORT"
    rm -f "$BACKUP_DIR/.plugin_checksum_stderr"
}
trap finalize_report EXIT

# Copy into quarantine (outside web root), delete, and log.
# remove_path <path> <reason> [noquar]
remove_path() {
    local p="$1" reason="$2" nq="${3:-}" dest
    [ -e "$p" ] || [ -L "$p" ] || return 0
    if [ -z "$nq" ]; then
        dest="$QUAR_DIR/$(printf '%s' "${p#./}" | sed 's#\.\./#_parent_/#g')"
        mkdir -p "$(dirname "$dest")"
        cp -a "$p" "$dest" 2>/dev/null
    else
        reason="$reason (not quarantined)"
    fi
    rm -rf -- "$p" && log_removed "$p" "$reason"
}

# Back up a file before editing it.
backup_before_edit() {
    local f="$1" dest="$QUAR_DIR/edited_originals/${1#./}"
    mkdir -p "$(dirname "$dest")"
    [ -e "$dest" ] || cp -a "$f" "$dest"
}

# ------------------------------------------------------------------------------
# Backdoor signatures & scanners
# ------------------------------------------------------------------------------
# High-confidence markers of known self-healing backdoor families
# (OC Backdoor / "OC Helper", "WP Compatibility Loader/Helpers" wpc_*).
BD_SIG='OC_MU_LOADED|OC_SELF_FILE|OC_KEY_DEFAULT|OC_TG_TOKEN|oc_heal_copies|oc_copy_paths|oc_self_delete|Plugin Name: OC (Backdoor|Helper)|WPC_BUILD|WPC_BOOTED|WPC_MT_DEFAULT|wpc_heal_tick|wpc_browser_links|wpc_key_ok|wpc_late_boot|HTTP_X_WPC_|Plugin Name: WP Compatibility (Loader|Helpers)'
BD_SQL_SIG='OC_MU_LOADED|OC_SELF_FILE|oc_heal_copies|OC_TG_TOKEN|WPC_BUILD|wpc_heal_tick|wpc_browser_links|HTTP_X_WPC_'
# Exact option names (deliberately NOT wpc_% - legit plugins use that prefix).
BD_OPTIONS="'oc_hide_login','oc_heal','oc_installer_admin','oc_installer_admin_pass','oc_installer_result','oc_installer_done','wpc_code','wpc_cfg','wpc_tg','wpc_events','_transient_oc_healed','_transient_timeout_oc_healed'"
BD_OPT_WHERE="option_name IN (${BD_OPTIONS}) OR option_name LIKE 'oc\\_installer\\_%' OR option_value REGEXP '${BD_SQL_SIG}'"

scan_backdoor_files() {
    grep -rlE "$BD_SIG" . \
        --include='*.php' --include='.*.php' --include='*.php[0-9]' --include='*.phtml' \
        --include='*.phar' --include='*.inc' --include='*.suspected' \
        --exclude-dir='pdm-scan' 2>/dev/null | sed 's#^\./##' | sort -u
}

# Self-copying dropper detection: PHP in high-risk spots (mu-plugins, wp-content
# root, uploads, languages) with byte-identical copies elsewhere on the site.
DROPIN_NAMES='^(advanced-cache|object-cache|db|db-error|maintenance|sunrise|fatal-error-handler|php-error|install|blog-deleted|blog-inactive|blog-suspended|index)\.php$'
scan_clones() {
    local zone_files f md5 size matches n
    zone_files=$( {
        find wp-content/mu-plugins -type f -name '*.php' -not -path '*/kinsta-mu-plugins/*' -not -name 'kinsta-mu-plugins.php' 2>/dev/null
        find wp-content -maxdepth 1 -type f -name '*.php' 2>/dev/null
        find wp-content/uploads wp-content/languages -type f -name '*.php' 2>/dev/null
    } | sort -u )
    [ -z "$zone_files" ] && return 0
    declare -A seen=()
    while IFS= read -r f; do
        [ -f "$f" ] || continue
        [[ "$(basename "$f")" =~ $DROPIN_NAMES ]] && continue
        size=$(wc -c < "$f" | tr -d ' ')
        [ "$size" -lt 1024 ] && continue
        md5=$(md5sum "$f" | cut -d' ' -f1)
        [ -n "${seen[$md5]:-}" ] && continue
        seen[$md5]=1
        matches=$(find . -type f -size "${size}c" \( -name '*.php' -o -name '.*.php' -o -name '*.php?' -o -name '*.phtml' \) -exec md5sum {} + 2>/dev/null \
            | awk -v m="$md5" '$1==m { $1=""; sub(/^ +/,""); sub(/^\.\//,""); print }')
        n=$(printf '%s\n' "$matches" | grep -c . || true)
        [ "$n" -ge 2 ] && printf '%s\n' "$matches"
    done <<< "$zone_files"
}

# Remove include/require lines in theme files that load a deleted file,
# plus the known "ocunlink" kill-switch block.
clean_theme_loaders() {
    local base tf theme_root
    for base in "$@"; do
        while IFS= read -r tf; do
            [ -f "$tf" ] || continue
            theme_root=$(echo "$tf" | cut -d/ -f1-3)
            if [ -n "$(find "$theme_root" -type f -name "$base" 2>/dev/null | head -1)" ]; then
                warn "$tf loads '$base' but that file still exists in the theme - left alone."
                log_review "$tf" "Loads '$base' (same name as removed malware) - verify the include is legitimate"
                continue
            fi
            backup_before_edit "$tf"
            awk -v n="$base" '!( index($0, n) && $0 ~ /(require|include)(_once)?/ )' "$tf" > "$tf.pdmtmp" && cat "$tf.pdmtmp" > "$tf" && rm -f "$tf.pdmtmp"
            log_edited "$tf" "Removed injected line(s) that load '$base'"
            done_msg "removed malware loader for '$base' from $tf"
        done < <(grep -rlF -- "$base" wp-content/themes/ --include='*.php' 2>/dev/null | xargs -r grep -lE "(require|include)(_once)?" 2>/dev/null)
    done
    while IFS= read -r tf; do
        [ -f "$tf" ] || continue
        backup_before_edit "$tf"
        awk 'skip==0 && /\$_GET\[.ocunlink.\]/ {skip=1; next} skip==1 { if ($0 ~ /^[[:space:]]*}[[:space:]]*$/) {skip=0}; next } {print}' "$tf" > "$tf.pdmtmp" && cat "$tf.pdmtmp" > "$tf" && rm -f "$tf.pdmtmp"
        log_edited "$tf" "Removed injected 'ocunlink' backdoor control block"
        done_msg "removed 'ocunlink' backdoor block from $tf"
    done < <(grep -rlE "\\\$_GET\[.ocunlink.\]" wp-content/themes/ --include='*.php' 2>/dev/null)
}

# ==============================================================================
#  WELCOME SCREEN
# ==============================================================================
clear 2>/dev/null || true
echo -e "${BLUE}${BOLD}"
echo "  ╔══════════════════════════════════════════════════════════════════╗"
echo "  ║            PDM  ·  WordPress Malware Cleanup  ·  v2              ║"
echo "  ╚══════════════════════════════════════════════════════════════════╝"
echo -e "${NC}"
echo -e "   Site:       ${BOLD}${SITE_URL:-unknown}${NC}"
echo -e "   Path:       $(pwd)"
echo -e "   WordPress:  ${WP_VERSION_STR:-unknown}"
echo -e "   Backup to:  $BACKUP_DIR"
echo
echo -e "   ${DIM}• Press ${NC}${BOLD}y${NC}${DIM} to apply a fix, any other key to skip it.${NC}"
echo -e "   ${DIM}• Everything removed is copied to a quarantine folder first.${NC}"
echo -e "   ${DIM}• A full report is saved when the script finishes (or is interrupted).${NC}"
echo
echo -e "   ${BOLD}Choose a mode:${NC}"
echo -e "     ${CYAN}1${NC}) Guided   - ask before every fix ${DIM}(recommended)${NC}"
echo -e "     ${CYAN}2${NC}) Express  - auto-fix confirmed malware, only ask about judgement calls"
printf "\n   Enter 1 or 2 [1]: "
read -r -n 1 MODE_CHOICE < /dev/tty || MODE_CHOICE=1
echo
[ "${MODE_CHOICE:-1}" = "2" ] && AUTO_MODE=1
echo -e "   Running in ${BOLD}$([ "$AUTO_MODE" = "1" ] && echo Express || echo Guided)${NC} mode."

# ==============================================================================
#  STEP 1: Safety snapshot
# ==============================================================================
step 1 "Safety Snapshot" "Database + wp-config.php backup before anything is touched."
working "Exporting database..."
wp db export "$BACKUP_DIR/pre_clean_db.sql" --quiet
cp wp-config.php "$BACKUP_DIR/wp-config.php.bak"
ok "Database and wp-config.php backed up to $BACKUP_DIR"

# ==============================================================================
#  STEP 2: Self-healing backdoor sweep
# ==============================================================================
step 2 "Self-Healing Backdoor Sweep" "Runs first so malware can't re-create itself while later steps load WordPress."

# --- Evidence about admin accounts, collected BEFORE disarming ---------------
RAW_ADMINS=$(wp db query "SELECT CONCAT_WS('|', u.ID, u.user_login, u.user_email, DATE(u.user_registered), IF(u.user_nicename='','(empty)',u.user_nicename)) FROM ${PREFIX}users u JOIN ${PREFIX}usermeta m ON m.user_id=u.ID WHERE m.meta_key='${PREFIX}capabilities' AND m.meta_value LIKE '%\"administrator\"%' ORDER BY u.ID;" --skip-column-names 2>/dev/null || true)
VISIBLE_ADMIN_IDS=$(wp user list --role=administrator --field=ID 2>/dev/null || true)
IOC_USER_IDS=""
WPC_CFG_VAL=$(wp db query "SELECT option_value FROM ${PREFIX}options WHERE option_name='wpc_cfg';" --skip-column-names 2>/dev/null || true)
IOC_USER_IDS+=" $(echo "$WPC_CFG_VAL" | grep -oE '"(u|h)";i:[0-9]+' | grep -oE '[0-9]+$' | tr '\n' ' ')"
IOC_USER_IDS+=" $(wp db query "SELECT option_value FROM ${PREFIX}options WHERE option_name='oc_installer_admin';" --skip-column-names 2>/dev/null | grep -oE '^[0-9]+$' || true)"
OC_HIDE_LOGIN=$(wp db query "SELECT option_value FROM ${PREFIX}options WHERE option_name='oc_hide_login';" --skip-column-names 2>/dev/null || true)
if [ -n "$OC_HIDE_LOGIN" ]; then
    OC_HIDE_LOGIN_SAFE=$(printf '%s' "$OC_HIDE_LOGIN" | tr -cd 'A-Za-z0-9_.@-')
    IOC_USER_IDS+=" $(wp db query "SELECT ID FROM ${PREFIX}users WHERE user_login='${OC_HIDE_LOGIN_SAFE}';" --skip-column-names 2>/dev/null || true)"
fi

# --- 2a. Disarm: malware code/config stored in the database ------------------
sub "2a · Malware stored in the database"
BD_OPT_HITS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE ${BD_OPT_WHERE};" --skip-column-names 2>/dev/null || true)
if [ -n "$BD_OPT_HITS" ]; then
    bad "Backdoor code/config found in ${PREFIX}options (this is how it re-installs itself):"
    show_list "$BD_OPT_HITS"
    if ask "Delete these options to disarm the self-healing?" high; then
        wp db query "DELETE FROM ${PREFIX}options WHERE ${BD_OPT_WHERE};"
        while IFS= read -r o; do [ -n "$o" ] && log_db "Deleted option: $o" "Backdoor code/config (self-healing source)"; done <<< "$BD_OPT_HITS"
        done_msg "backdoor options deleted"
    else
        log_review_list "$BD_OPT_HITS" "Backdoor option in ${PREFIX}options - NOT deleted (skipped)"
    fi
else
    ok "No known backdoor entries in ${PREFIX}options"
fi

PHP_OPTS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE option_value LIKE '%<?php%' AND option_name NOT LIKE '\\_transient%' AND option_name NOT LIKE '\\_site\\_transient%';" --skip-column-names 2>/dev/null || true)
if [ -n "$PHP_OPTS" ]; then
    warn "These options contain raw PHP source code (unusual - malware often stores itself this way):"
    show_list "$PHP_OPTS"
    if ask "Delete ALL of these options?"; then
        while IFS= read -r opt; do
            [ -z "$opt" ] && continue
            OPT_SAFE=$(printf '%s' "$opt" | sed "s/'/''/g")
            wp db query "DELETE FROM ${PREFIX}options WHERE option_name='${OPT_SAFE}';"
            log_db "Deleted option: $opt" "Contained raw PHP source code"
        done <<< "$PHP_OPTS"
        done_msg "PHP-bearing options deleted"
    else
        log_review_list "$PHP_OPTS" "Option contains raw '<?php' source - review its contents"
    fi
fi

# --- 2b. Backdoor files & self-copying clones ---------------------------------
sub "2b · Backdoor files"
working "Scanning the whole site for backdoor signatures and self-copying files..."
BD_FILES=$( { scan_backdoor_files; scan_clones; } | sed 's#^\./##' | sort -u )
OUTSIDE_HITS=""
[ -e "../oc/events.log" ] && OUTSIDE_HITS="../oc"

if [ -n "$BD_FILES" ] || [ -n "$OUTSIDE_HITS" ]; then
    bad "Backdoor files / self-replicating copies found:"
    show_list "$BD_FILES" 25
    [ -n "$OUTSIDE_HITS" ] && echo "      • $OUTSIDE_HITS/  (outside web root - backdoor activity log)"
    info "Note: these backdoors fake file dates, so 'last modified' can't be trusted."
    if ask "Remove ALL of these (copies kept in quarantine)?" high; then
        DELETED_BASENAMES=()
        while IFS= read -r f; do
            [ -z "$f" ] && continue
            if [[ "$f" =~ ^wp-content/plugins/([^/]+)/ ]]; then
                PSLUG="${BASH_REMATCH[1]}"
                CLEAN_LEFT=$(grep -rLE "$BD_SIG" "wp-content/plugins/$PSLUG" --include='*.php' 2>/dev/null | grep -v '/index\.php$' || true)
                if [ -z "$CLEAN_LEFT" ] && [ -d "wp-content/plugins/$PSLUG" ]; then
                    remove_path "wp-content/plugins/$PSLUG" "Malicious plugin (every PHP file is backdoor code)"
                    done_msg "removed malicious plugin folder wp-content/plugins/$PSLUG"
                    continue
                fi
            fi
            [ -e "$f" ] || continue
            DELETED_BASENAMES+=("$(basename "$f")")
            remove_path "$f" "Backdoor file (signature match or self-replicating copy)"
            done_msg "removed $f"
        done <<< "$BD_FILES"
        [ -n "$OUTSIDE_HITS" ] && remove_path "$OUTSIDE_HITS" "Backdoor activity log folder outside web root" && done_msg "removed $OUTSIDE_HITS"

        if [ ${#DELETED_BASENAMES[@]} -gt 0 ]; then
            mapfile -t UNIQUE_BASES < <(printf '%s\n' "${DELETED_BASENAMES[@]}" | sort -u)
            clean_theme_loaders "${UNIQUE_BASES[@]}"
        else
            clean_theme_loaders
        fi

        for PASS in 1 2 3; do
            RESPAWN=$( { scan_backdoor_files; scan_clones; } | sed 's#^\./##' | sort -u )
            [ -z "$RESPAWN" ] && break
            warn "Re-check $PASS: copies re-appeared - removing again:"
            show_list "$RESPAWN"
            while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Backdoor copy that re-spawned during cleanup"; done <<< "$RESPAWN"
            sleep 2
        done
        if [ -z "$( { scan_backdoor_files; scan_clones; } )" ]; then
            ok "Backdoor file sweep verified clean"
        else
            bad "Copies keep re-appearing! Restart PHP in MyKinsta (Tools > Restart PHP), then run this again."
            log_review "Backdoor files" "Kept re-appearing during cleanup - restart PHP and re-run"
        fi
    else
        log_review_list "$BD_FILES" "Backdoor file - NOT removed (skipped)"
    fi
else
    ok "No known backdoor files or self-copying droppers"
    if grep -rqE "oc-helper\.php|\\\$_GET\[.ocunlink.\]" wp-content/themes/ --include='*.php' 2>/dev/null; then
        bad "Leftover backdoor loader lines in theme files:"
        show_list "$(grep -rnE "oc-helper\.php|\\\$_GET\[.ocunlink.\]" wp-content/themes/ --include='*.php')"
        if ask "Remove these loader lines?" high; then
            clean_theme_loaders "oc-helper.php"
        else
            log_review "Theme loader lines (oc-helper / ocunlink)" "NOT removed (skipped)"
        fi
    fi
fi

THEME_GET_HITS=$(grep -rnE "\\\$_(GET|REQUEST|POST)\[[^]]+\].*(unlink|wp_set_auth_cookie|file_put_contents|eval|assert|base64_decode)|(unlink|wp_set_auth_cookie|file_put_contents)\(.*\\\$_(GET|REQUEST|POST)" wp-content/themes/*/functions.php 2>/dev/null || true)
if [ -n "$THEME_GET_HITS" ]; then
    warn "Theme functions.php lines using URL/form input with dangerous functions (check by hand):"
    show_list "$THEME_GET_HITS"
    log_review_list "$THEME_GET_HITS" "Theme code uses request input with dangerous function"
fi

# --- 2c. Hidden / backdoor administrator accounts ----------------------------
sub "2c · Administrator accounts (read straight from the database)"
FLAGGED_IDS=()
SAFE_ADMIN_ID=""
if [ -n "$RAW_ADMINS" ]; then
    printf "  ${DIM}%-6s  %-24s  %-30s  %-10s  %s${NC}\n" "ID" "LOGIN" "EMAIL" "CREATED" "FLAGS"
    while IFS='|' read -r UID_ ULOGIN UEMAIL UREG UNICE; do
        [ -z "$UID_" ] && continue
        FLAGS=""
        if [ -n "$VISIBLE_ADMIN_IDS" ] && ! echo "$VISIBLE_ADMIN_IDS" | grep -qx "$UID_"; then FLAGS+="hidden-from-WP "; fi
        if echo " $IOC_USER_IDS " | grep -q " $UID_ "; then FLAGS+="backdoor-config "; fi
        if [[ "$UEMAIL" =~ @example\.(com|net|org)$ ]]; then FLAGS+="fake-email "; fi
        if [ "$UNICE" = "(empty)" ]; then FLAGS+="direct-DB-insert "; fi
        if [[ "$ULOGIN" =~ ^oc(god[0-9]*|user_[0-9a-f]+|[0-9]{5})$ ]]; then FLAGS+="known-backdoor-name "; fi
        if [ -n "$FLAGS" ]; then
            FLAGGED_IDS+=("$UID_|$ULOGIN|$FLAGS")
            printf "  ${RED}%-6s  %-24s  %-30s  %-10s  ✖ %s${NC}\n" "$UID_" "${ULOGIN:0:24}" "${UEMAIL:0:30}" "$UREG" "$FLAGS"
        else
            [ -z "$SAFE_ADMIN_ID" ] && SAFE_ADMIN_ID="$UID_"
            printf "  %-6s  %-24s  %-30s  %-10s  ${GREEN}✔${NC}\n" "$UID_" "${ULOGIN:0:24}" "${UEMAIL:0:30}" "$UREG"
        fi
    done <<< "$RAW_ADMINS"
fi
VIS_COUNT=$(echo "$VISIBLE_ADMIN_IDS" | grep -c . || true)
RAW_COUNT=$(echo "$RAW_ADMINS" | grep -c . || true)
info "Admins WordPress shows: $VIS_COUNT  ·  Admins actually in database: $RAW_COUNT"

if [ ${#FLAGGED_IDS[@]} -gt 0 ]; then
    bad "${#FLAGGED_IDS[@]} suspicious administrator account(s)."
    if [ -z "$SAFE_ADMIN_ID" ]; then
        warn "No clean admin available to hand their content to - delete them manually."
        for entry in "${FLAGGED_IDS[@]}"; do log_review "Admin user: ${entry//|/ / }" "Suspicious admin - not deleted (no clean admin to reassign to)"; done
    else
        for entry in "${FLAGGED_IDS[@]}"; do
            IFS='|' read -r FID FLOGIN FFLAGS <<< "$entry"
            if ask "Delete admin '$FLOGIN' (ID $FID)? Its content goes to user ID $SAFE_ADMIN_ID"; then
                if wp user delete "$FID" --reassign="$SAFE_ADMIN_ID" --yes >/dev/null 2>&1; then
                    :
                else
                    wp db query "UPDATE ${PREFIX}posts SET post_author=${SAFE_ADMIN_ID} WHERE post_author=${FID}; DELETE FROM ${PREFIX}usermeta WHERE user_id=${FID}; DELETE FROM ${PREFIX}users WHERE ID=${FID};"
                fi
                log_db "Deleted admin user '$FLOGIN' (ID $FID)" "Flags: $FFLAGS; content reassigned to ID $SAFE_ADMIN_ID"
                done_msg "deleted user $FLOGIN"
            else
                log_review "Admin user '$FLOGIN' (ID $FID)" "Flagged: $FFLAGS - NOT deleted (skipped)"
            fi
        done
    fi
else
    ok "No hidden or backdoor-pattern admin accounts"
fi

# --- 2d. Payloads inside page builders / snippet plugins ---------------------
sub "2d · Page builder & code-snippet injections"
FOUND_2D=0
EL_HITS=$(wp db query "SELECT DISTINCT post_id FROM ${PREFIX}postmeta WHERE meta_key='_elementor_data' AND (meta_value LIKE '%ocwx%' OR meta_value REGEXP 'atob\\\\(|String\\\\.fromCharCode|document\\\\.write\\\\(unescape');" --skip-column-names 2>/dev/null || true)
if [ -n "$EL_HITS" ]; then
    FOUND_2D=1
    bad "Elementor pages with injected scripts (post IDs): $(echo $EL_HITS)"
    info "Open each in Elementor and delete the injected HTML widget (usually the LAST section), or restore a clean revision."
    for id in $EL_HITS; do log_review "Elementor post ID $id" "Injected script in _elementor_data - remove the injected HTML widget"; done
fi

SNIP_TABLE=$(wp db query "SHOW TABLES LIKE '${PREFIX}snippets';" --skip-column-names 2>/dev/null || true)
if [ -n "$SNIP_TABLE" ]; then
    SNIP_HITS=$(wp db query "SELECT id, name FROM ${PREFIX}snippets WHERE code REGEXP '${BD_SQL_SIG}|wp_set_auth_cookie|base64_decode|eval\\\\(';" --skip-column-names 2>/dev/null || true)
    if [ -n "$SNIP_HITS" ]; then
        FOUND_2D=1
        bad "Suspicious Code Snippets entries:"
        show_list "$SNIP_HITS"
        if ask "Delete these snippets?"; then
            SNIP_IDS=$(echo "$SNIP_HITS" | awk '{print $1}' | grep -E '^[0-9]+$' | paste -sd, -)
            [ -n "$SNIP_IDS" ] && wp db query "DELETE FROM ${PREFIX}snippets WHERE id IN (${SNIP_IDS});"
            log_db "Deleted Code Snippets IDs: $SNIP_IDS" "Contained backdoor/obfuscation code"
            done_msg "snippets deleted"
        else
            log_review_list "$SNIP_HITS" "Suspicious Code Snippets entry - NOT deleted"
        fi
    fi
fi

WPCODE_HITS=$(wp db query "SELECT ID FROM ${PREFIX}posts WHERE post_type='wpcode' AND post_content REGEXP '${BD_SQL_SIG}|wp_set_auth_cookie';" --skip-column-names 2>/dev/null || true)
if [ -n "$WPCODE_HITS" ]; then
    FOUND_2D=1
    bad "Suspicious WPCode snippets (post IDs): $(echo $WPCODE_HITS)"
    if ask "Delete these WPCode snippets?"; then
        for id in $WPCODE_HITS; do
            wp db query "DELETE FROM ${PREFIX}postmeta WHERE post_id=${id}; DELETE FROM ${PREFIX}posts WHERE ID=${id};"
            log_db "Deleted WPCode snippet post ID $id" "Contained backdoor code"
        done
        done_msg "WPCode snippets deleted"
    else
        for id in $WPCODE_HITS; do log_review "WPCode snippet post ID $id" "Suspicious - NOT deleted"; done
    fi
fi
[ "$FOUND_2D" = "0" ] && ok "No injections in Elementor, Code Snippets or WPCode"

# ==============================================================================
#  STEP 3: Remove WP File Manager
# ==============================================================================
step 3 "Remove WP File Manager" "We never use it, and it's a common way attackers get in."
FM_PATHS=""
for slug in wp-file-manager wp-file-manager-pro; do
    [ -d "wp-content/plugins/$slug" ] && FM_PATHS+="wp-content/plugins/$slug"$'\n'
done
for leftover in .tmb wp-content/uploads/wp-file-manager wp-content/uploads/wp-file-manager-pro ../wpfm-private-backups; do
    [ -e "$leftover" ] && FM_PATHS+="$leftover"$'\n'
done
FM_PATHS=$(printf '%s' "$FM_PATHS" | grep . || true)
FM_TABLE=$(wp db query "SHOW TABLES LIKE '${PREFIX}wpfm\\_backup';" --skip-column-names 2>/dev/null || true)
FM_OPTS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE option_name LIKE 'wp\\_file\\_manager%' OR option_name LIKE 'wpfm\\_%';" --skip-column-names 2>/dev/null || true)

if [ -n "$FM_PATHS" ] || [ -n "$FM_TABLE" ] || [ -n "$FM_OPTS" ]; then
    bad "WP File Manager (or its leftovers) found:"
    [ -n "$FM_PATHS" ] && show_list "$FM_PATHS"
    [ -n "$FM_TABLE" ] && echo "      • database table: $FM_TABLE"
    [ -n "$FM_OPTS" ]  && echo "      • $(echo "$FM_OPTS" | grep -c .) settings rows in ${PREFIX}options"
    if ask "Remove WP File Manager and all of its leftovers?" high; then
        for slug in wp-file-manager wp-file-manager-pro; do
            [ -d "wp-content/plugins/$slug" ] && wp plugin deactivate "$slug" --quiet >/dev/null 2>&1 || true
        done
        while IFS= read -r p; do
            [ -z "$p" ] && continue
            if [ "$p" = "../wpfm-private-backups" ]; then
                remove_path "$p" "WP File Manager backup archives" noquar
            else
                remove_path "$p" "WP File Manager plugin / leftover (never used by PDM)"
            fi
        done <<< "$FM_PATHS"
        if [ -n "$FM_TABLE" ]; then
            wp db query "DROP TABLE IF EXISTS \`${FM_TABLE}\`;"
            log_db "Dropped table $FM_TABLE" "WP File Manager backup table"
        fi
        if [ -n "$FM_OPTS" ]; then
            wp db query "DELETE FROM ${PREFIX}options WHERE option_name LIKE 'wp\\_file\\_manager%' OR option_name LIKE 'wpfm\\_%';"
            while IFS= read -r o; do [ -n "$o" ] && log_db "Deleted option: $o" "WP File Manager setting"; done <<< "$FM_OPTS"
        fi
        done_msg "WP File Manager removed"
    else
        log_review_list "$FM_PATHS" "WP File Manager / leftover - NOT removed (skipped)"
    fi
else
    ok "WP File Manager is not installed"
fi

# ==============================================================================
#  STEP 4: WordPress core & plugin integrity
# ==============================================================================
step 4 "WordPress Core & Plugin Integrity" "Compares every core and repository-plugin file against official checksums."
sub "4a · WordPress core"
working "Verifying core checksums..."
VERIFY_OUT=$(wp core verify-checksums --include-root 2>&1)
VERIFY_RC=$?
if [ $VERIFY_RC -ne 0 ]; then
    MODIFIED_CORE=$(echo "$VERIFY_OUT" | grep -oE "File doesn't verify against checksum: .*" | sed 's/^.*checksum: //' || true)
    CORE_EXTRAS=$(echo "$VERIFY_OUT" | grep -oE "File should not exist: .*" | sed 's/^File should not exist: //' | grep -E '^(wp-admin|wp-includes)/' || true)
    ROOT_EXTRAS=$(echo "$VERIFY_OUT" | grep -oE "File should not exist: .*" | sed 's/^File should not exist: //' | grep -vE '^(wp-admin|wp-includes)/' || true)

    if [ -n "$MODIFIED_CORE" ]; then
        bad "Modified WordPress core files:"
        show_list "$MODIFIED_CORE"
    else
        warn "Core verification reported problems (details below)."
    fi
    if ask "Reinstall clean WordPress core files (same version)?" high; then
        WP_VER=$(wp core version)
        wp core download --version="$WP_VER" --force --skip-content --quiet
        log_edited "WordPress core (wp-admin/, wp-includes/, root core files)" "Reinstalled clean core v$WP_VER"
        done_msg "core files restored to clean v$WP_VER"
    else
        log_review_list "$MODIFIED_CORE" "Modified core file - NOT reinstalled (skipped)"
    fi

    if [ -n "$CORE_EXTRAS" ]; then
        bad "Extra files hiding inside wp-admin/ or wp-includes/ (a reinstall does NOT remove these):"
        show_list "$CORE_EXTRAS"
        if ask "Remove these extra files?" high; then
            while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Not part of WordPress core (extra file in core folder)"; done <<< "$CORE_EXTRAS"
            find wp-admin wp-includes -mindepth 1 -type d -empty -delete 2>/dev/null
            done_msg "extra core-folder files removed"
        else
            log_review_list "$CORE_EXTRAS" "Extra file in core folder - NOT removed (skipped)"
        fi
    fi
    if [ -n "$ROOT_EXTRAS" ]; then
        warn "Extra files in the site root (often custom & legit - not auto-removed):"
        while IFS= read -r f; do
            [ -z "$f" ] && continue
            if [[ "$f" =~ \.(php|phtml|phar)$ ]] && grep -qE "$BD_SIG|eval\s*\(|base64_decode|gzinflate|assert\s*\(\s*\\\$_" "$f" 2>/dev/null; then
                echo -e "      ${RED}• $f   ← contains suspicious code!${NC}"
                log_review "$f" "Extra file in site root containing suspicious code"
            else
                echo "      • $f"
                log_review "$f" "Extra (non-core) file in site root - confirm it's yours"
            fi
        done <<< "$ROOT_EXTRAS"
    fi
else
    ok "WordPress core and root files verified clean"
fi

sub "4b · Repository plugins"
working "Verifying plugin checksums..."
PLUG_OUT=$(wp plugin verify-checksums --all --format=csv 2>"$BACKUP_DIR/.plugin_checksum_stderr" || true)
PLUG_SKIPPED=$(grep -c "Could not retrieve" "$BACKUP_DIR/.plugin_checksum_stderr" 2>/dev/null || true)
PLUG_ROWS=$(echo "$PLUG_OUT" | tail -n +2 | grep . || true)
PLUGINS_FLAGGED=""
if [ -n "$PLUG_ROWS" ]; then
    bad "Plugin files that don't match the official versions:"
    show_list "$(echo "$PLUG_ROWS" | awk -F, '{print $1": "$2"  ("$3")"}')"
    PLUGINS_FLAGGED=$(echo "$PLUG_ROWS" | cut -d, -f1 | sort -u | tr '\n' ' ')
    while IFS=, read -r pn pf pm; do log_review "wp-content/plugins/$pn/$pf" "Plugin checksum mismatch: $pm"; done <<< "$PLUG_ROWS"
    info "Fix: reinstall these in Step 9 → $PLUGINS_FLAGGED"
else
    ok "All verifiable repository plugins match the official files"
fi
info "${PLUG_SKIPPED:-0} premium/custom plugin(s) couldn't be verified (normal)."

# ==============================================================================
#  STEP 5: Config files, drop-ins & mu-plugins
# ==============================================================================
step 5 "Config Files, Drop-ins & mu-plugins"

sub "5a · wp-config.php"
CONFIG_HITS=$(grep -nE "(@include|eval\s*\(|base64_decode|gzinflate|\\x[0-9a-fA-F]{2}|ALLOW_UNFILTERED_UPLOADS.*true)" wp-config.php | grep -vE "define\(\s*['\"](AUTH|SECURE_AUTH|LOGGED_IN|NONCE)_(KEY|SALT)['\"]" || true)
CONFIG_HITS2=$(grep -nE "(include|require)(_once)?\s*\(?" wp-config.php | grep -v "wp-settings.php" || true)
CONFIG_HITS3=$(grep -nE "$BD_SIG|wp-compat\.php|oc-helper\.php|ocbd" wp-config.php || true)
CONFIG_ALL=$(printf '%s\n%s\n%s\n' "$CONFIG_HITS" "$CONFIG_HITS2" "$CONFIG_HITS3" | grep . | sort -u -t: -k1,1n || true)
if [ -n "$CONFIG_ALL" ]; then
    bad "Suspicious lines in wp-config.php (edit by hand: nano wp-config.php):"
    show_list "$CONFIG_ALL"
    log_review_list "$CONFIG_ALL" "wp-config.php suspicious line - remove manually if injected"
else
    ok "wp-config.php looks clean"
fi

sub "5b · .user.ini / php.ini"
INI_FILES=$(find . -maxdepth 3 \( -name ".user.ini" -o -name "php.ini" \) 2>/dev/null)
if [ -n "$INI_FILES" ]; then
    warn "PHP config override files found (check for auto_prepend_file):"
    show_list "$INI_FILES"
    PREPEND=$(grep -Hn "auto_prepend_file\|auto_append_file" $INI_FILES 2>/dev/null || true)
    [ -n "$PREPEND" ] && bad "auto_prepend/append found:" && show_list "$PREPEND"
    log_review_list "$INI_FILES" ".user.ini/php.ini override - check for auto_prepend_file backdoor"
else
    ok "No .user.ini or php.ini overrides"
fi

sub "5c · Drop-ins & loose files in wp-content/"
DROPINS=$(find wp-content/ -maxdepth 1 -type f \( -name "db.php" -o -name "db-error.php" -o -name "maintenance.php" -o -name "sunrise.php" -o -name "blog-deleted.php" -o -name "fatal-error-handler.php" \) 2>/dev/null)
if [ -n "$DROPINS" ]; then
    warn "WordPress drop-in files present (verify they belong to a real plugin):"
    show_list "$DROPINS"
    log_review_list "$DROPINS" "WordPress drop-in - verify legitimacy"
fi
LOOSE_PHP=$(find wp-content/ -maxdepth 1 -type f \( -name "*.php" -o -name ".*.php" \) 2>/dev/null | grep -vE '/(index|advanced-cache|object-cache|db|db-error|maintenance|sunrise|blog-deleted|blog-inactive|blog-suspended|fatal-error-handler|php-error|install)\.php$' || true)
if [ -n "$LOOSE_PHP" ]; then
    bad "Non-standard PHP files sitting loose in wp-content/ (common backdoor spot):"
    show_list "$LOOSE_PHP"
    if ask "Remove these files?"; then
        while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Non-standard PHP loose in wp-content/"; done <<< "$LOOSE_PHP"
        done_msg "loose wp-content PHP files removed"
    else
        log_review_list "$LOOSE_PHP" "Non-standard PHP in wp-content/ - NOT removed"
    fi
fi
[ -z "$DROPINS" ] && [ -z "$LOOSE_PHP" ] && ok "No unexpected drop-ins or loose PHP in wp-content/"

sub "5d · mu-plugins (should only contain Kinsta's files)"
if [ -d "wp-content/mu-plugins" ]; then
    ROGUE_MU=$(find wp-content/mu-plugins/ -maxdepth 2 -not -path "wp-content/mu-plugins/" -not -name "kinsta-mu-plugins.php" -not -path "wp-content/mu-plugins/kinsta-mu-plugins*" 2>/dev/null)
    if [ -n "$ROGUE_MU" ]; then
        bad "Non-Kinsta files in mu-plugins:"
        show_list "$ROGUE_MU"
        if ask "Remove these non-Kinsta mu-plugins?"; then
            while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Non-Kinsta mu-plugin"; done <<< "$ROGUE_MU"
            done_msg "rogue mu-plugins removed"
        else
            log_review_list "$ROGUE_MU" "Non-Kinsta mu-plugin - NOT removed"
        fi
    else
        ok "Only Kinsta's files in mu-plugins"
    fi
else
    ok "No mu-plugins folder"
fi

# ==============================================================================
#  STEP 6: File system scan
# ==============================================================================
step 6 "File System Scan" "Uploads, fake images, hidden files, symlinks, themes and obfuscated code."

sub "6a · Executable files in uploads/"
UPLOAD_EXEC=()
while IFS= read -r file; do
    BNAME=$(basename "$file")
    if [[ "$BNAME" == "index.php" ]]; then
        FILE_SIZE=$(wc -c < "$file" | tr -d ' ')
        if [ "$FILE_SIZE" -le 60 ] && ! grep -qE "(eval|include|require|curl|base64|file_get_contents|\$_)" "$file" 2>/dev/null; then
            continue
        fi
    elif [[ "$BNAME" == ".htaccess" ]]; then
        if [[ "$file" == wp-content/uploads/forminator/* || "$file" == wp-content/uploads/mainwp/* ]] && ! grep -qiE "(AddHandler|SetHandler|AddType|php_value|php_flag|auto_prepend_file|RewriteRule.*http)" "$file" 2>/dev/null; then
            continue
        fi
    fi
    UPLOAD_EXEC+=("$file")
done < <(find wp-content/uploads/ -type f \( -name "*.php" -o -name "*.phtml" -o -name "*.php5" -o -name "*.php7" -o -name "*.phar" -o -name "*.suspected" -o -name ".htaccess" \) 2>/dev/null)

if [ ${#UPLOAD_EXEC[@]} -gt 0 ]; then
    bad "Scripts or .htaccess files inside uploads/:"
    show_list "$(printf "%s\n" "${UPLOAD_EXEC[@]}")"
    if ask "Remove these files from uploads?"; then
        for f in "${UPLOAD_EXEC[@]}"; do remove_path "$f" "Executable/.htaccess inside uploads/"; done
        done_msg "uploads cleaned"
    else
        log_review_list "$(printf "%s\n" "${UPLOAD_EXEC[@]}")" "Executable/.htaccess in uploads/ - NOT removed"
    fi
else
    ok "No scripts or .htaccess files in uploads/"
fi

sub "6b · PHP inside languages/"
LANG_PHP=$(find wp-content/languages/ -type f \( -name "*.php" -o -name ".*.php" -o -name "*.phtml" -o -name "*.phar" \) 2>/dev/null | grep -vE '\.l10n\.php$|/index\.php$' || true)
if [ -n "$LANG_PHP" ]; then
    bad "PHP files in languages/ (only translation files belong there):"
    show_list "$LANG_PHP"
    if ask "Remove these files?" high; then
        while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "PHP inside languages/ folder"; done <<< "$LANG_PHP"
        done_msg "languages folder cleaned"
    else
        log_review_list "$LANG_PHP" "PHP in languages/ - NOT removed"
    fi
else
    ok "No PHP in languages/"
fi

sub "6c · Fake images containing PHP"
FAKE_IMAGES=$(grep -rlE "<\?php|eval\s*\(\s*base64_decode" wp-content/uploads/ --include="*.jpg" --include="*.jpeg" --include="*.png" --include="*.gif" --include="*.ico" 2>/dev/null || true)
if [ -n "$FAKE_IMAGES" ]; then
    bad "Image files with PHP code hidden inside:"
    show_list "$FAKE_IMAGES"
    if ask "Remove these fake images?" high; then
        while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Image file containing PHP code (polyglot)"; done <<< "$FAKE_IMAGES"
        done_msg "fake images removed"
    else
        log_review_list "$FAKE_IMAGES" "Image containing PHP - NOT removed"
    fi
else
    ok "No PHP hidden in images"
fi

sub "6d · Symbolic links"
SYMLINKS=$(find . -maxdepth 4 -type l 2>/dev/null)
if [ -n "$SYMLINKS" ]; then
    warn "Symbolic links found (verify they're legitimate):"
    show_list "$(ls -la $SYMLINKS 2>/dev/null | awk '{print $(NF-2), $(NF-1), $NF}')"
    log_review_list "$SYMLINKS" "Symbolic link - verify target is legitimate"
else
    ok "No symbolic links"
fi

sub "6e · Node/React build files in themes"
THEME_BUILD_FILES=$(find wp-content/themes/ -maxdepth 3 \( -name "node_modules" -o -name "package.json" -o -name "package-lock.json" -o -name "yarn.lock" -o -name "webpack.config.js" -o -name "vite.config.js" \) 2>/dev/null)
if [ -n "$THEME_BUILD_FILES" ]; then
    warn "Unexpected Node/React build files in themes:"
    show_list "$THEME_BUILD_FILES"
    if ask "Remove these build files?"; then
        while IFS= read -r f; do
            [ -z "$f" ] && continue
            if [ "$(basename "$f")" = "node_modules" ]; then
                remove_path "$f" "Node build artifact in theme" noquar
            else
                remove_path "$f" "Node build artifact in theme"
            fi
        done <<< "$THEME_BUILD_FILES"
        done_msg "build artifacts removed"
    else
        log_review_list "$THEME_BUILD_FILES" "Node build file in theme - NOT removed"
    fi
else
    ok "No Node/React build artifacts in themes"
fi

sub "6f · Hidden dotfiles"
HIDDEN_FILES=$(find wp-content/ wp-includes/ -name ".*" \
    -not -name "." -not -name ".." -not -name ".htaccess" \
    -not -name ".gitignore" -not -name ".gitattributes" -not -name ".gitkeep" -not -name ".github" \
    -not -name ".distignore" -not -name ".gitleaks.toml" -not -name ".circleci" \
    -not -name ".phpcs.xml" -not -name ".phpcs.dir.xml" -not -name ".phpcs.dir.phpcompatibility.xml" \
    -not -name ".mddoc.xml" -not -name ".helpers" -not -name ".editorconfig" \
    -not -name ".eslintrc*" -not -name ".prettierrc*" -not -name ".babelrc" -not -name ".browserslistrc" \
    2>/dev/null)
if [ -n "$HIDDEN_FILES" ]; then
    HIDDEN_PHP=$(echo "$HIDDEN_FILES" | grep -E '/\.[^/]*\.(php[0-9]?|phtml|phar)$' || true)
    HIDDEN_OTHER=$(echo "$HIDDEN_FILES" | grep -vE '/\.[^/]*\.(php[0-9]?|phtml|phar)$' || true)
    if [ -n "$HIDDEN_PHP" ]; then
        bad "Hidden PHP files (never legitimate):"
        show_list "$HIDDEN_PHP"
        if ask "Remove hidden PHP files?" high; then
            while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Hidden PHP file"; done <<< "$HIDDEN_PHP"
            done_msg "hidden PHP files removed"
        else
            log_review_list "$HIDDEN_PHP" "Hidden PHP file - NOT removed"
        fi
    fi
    if [ -n "$HIDDEN_OTHER" ]; then
        warn "Other non-standard hidden files (check by hand):"
        show_list "$HIDDEN_OTHER"
        log_review_list "$HIDDEN_OTHER" "Non-standard hidden file/folder"
    fi
else
    ok "No suspicious hidden files"
fi

sub "6g · Obfuscated PHP code (plugins, themes, mu-plugins, languages)"
working "Scanning code..."
SCAN_LOG="$BACKUP_DIR/obfuscation_hits.txt"
PATTERN="(goto [a-zA-Z0-9_]+;.*\\\x[0-9a-fA-F]{2}|eval\s*\(\s*base64_decode|eval\s*\(\s*gzinflate|\\x[0-9a-fA-F]{2}\\x[0-9a-fA-F]{2}\\x[0-9a-fA-F]{2}|\$GLOBALS\[['\"][a-zA-Z0-9_]+['\"]\])"
grep -rnE "$PATTERN" wp-content/plugins/ wp-content/themes/ wp-content/mu-plugins/ wp-content/languages/ \
    --exclude-dir="pdm-scan" \
    --exclude-dir="twentytwenty*" \
    > "$SCAN_LOG" 2>/dev/null || true
HIT_COUNT=$(wc -l < "$SCAN_LOG" | tr -d ' ')
if [ "$HIT_COUNT" -gt 0 ]; then
    warn "$HIT_COUNT obfuscation-pattern matches. Folders with the most hits:"
    OBF_DIRS=$(cut -d: -f1 "$SCAN_LOG" | awk -F/ '{print $1"/"$2"/"$3}' | sort | uniq -c | sort -nr | awk '{print $2"  ("$1" hits)"}')
    show_list "$OBF_DIRS" 10
    info "Many premium plugins trigger this legitimately. Full list: $SCAN_LOG"
    log_review_list "$OBF_DIRS" "Obfuscation pattern matches - see obfuscation_hits.txt"
else
    ok "No obfuscated PHP signatures"
fi

sub "6h · Malicious JavaScript (themes & uploads)"
JS_LOG="$BACKUP_DIR/js_injection_hits.txt"
grep -rnE "(String\.fromCharCode\s*\([0-9,\s]{20,}\)|document\.write\s*\(\s*unescape|atob\s*\(\s*['\"][A-Za-z0-9+/=]{40,}['\"])" wp-content/themes/ wp-content/uploads/ --include="*.js" > "$JS_LOG" 2>/dev/null || true
JS_COUNT=$(wc -l < "$JS_LOG" | tr -d ' ')
if [ "$JS_COUNT" -gt 0 ]; then
    warn "$JS_COUNT suspicious obfuscated JS lines (see $JS_LOG)"
    log_review_list "$(cut -d: -f1 "$JS_LOG" | sort -u)" "Obfuscated JavaScript (possible skimmer/redirect) - see js_injection_hits.txt"
else
    ok "No obfuscated JS skimmers/redirects"
fi

sub "6i · Installed themes"
wp theme list --fields=name,status,version 2>/dev/null | sed 's/^/    /'

# ==============================================================================
#  STEP 7: Database checks
# ==============================================================================
step 7 "Database Checks" "Registration settings, suspicious options, widgets and post content."
SITEURL_VAL=$(wp option get siteurl 2>/dev/null)
HOME_VAL=$(wp option get home 2>/dev/null)
info "siteurl: $SITEURL_VAL   ·   home: $HOME_VAL"
if [ "$SITEURL_VAL" != "$HOME_VAL" ]; then
    warn "siteurl and home differ - make sure neither points to a foreign domain."
    log_review "siteurl=$SITEURL_VAL / home=$HOME_VAL" "Site URLs differ - verify"
fi

sub "7a · User registration"
CAN_REG=$(wp option get users_can_register 2>/dev/null || echo "0")
DEF_ROLE=$(wp option get default_role 2>/dev/null || echo "subscriber")
if [ "$DEF_ROLE" = "administrator" ] || [ "$CAN_REG" = "1" ]; then
    bad "Registration: anyone can register = $CAN_REG, new users get role = '$DEF_ROLE'"
    if [ "$DEF_ROLE" = "administrator" ]; then
        if ask "Reset the default role for new users to 'subscriber'?" high; then
            wp option update default_role subscriber --quiet
            log_db "default_role: administrator → subscriber" "New registrations were getting admin"
            done_msg "default role reset"
        else
            log_review "default_role = administrator" "NOT fixed (skipped)"
        fi
    fi
    [ "$CAN_REG" = "1" ] && log_review "users_can_register = 1" "Open registration enabled - disable if not needed (Settings > General)"
else
    ok "Registration settings safe (open registration: $CAN_REG, default role: $DEF_ROLE)"
fi

sub "7b · Suspicious options"
FOUND_7B=0
MD5_OPTS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE option_name REGEXP '^[a-f0-9]{32}$';" --skip-column-names)
if [ -n "$MD5_OPTS" ]; then
    FOUND_7B=1
    bad "Options with random 32-character names:"
    show_list "$MD5_OPTS"
    if ask "Delete these options?"; then
        wp db query "DELETE FROM ${PREFIX}options WHERE option_name REGEXP '^[a-f0-9]{32}$';"
        while IFS= read -r o; do [ -n "$o" ] && log_db "Deleted option: $o" "Random 32-char hex option name"; done <<< "$MD5_OPTS"
        done_msg "deleted"
    else
        log_review_list "$MD5_OPTS" "32-char hex option - NOT deleted"
    fi
fi
KNOWN_BAD_OPTS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE option_name LIKE 'prs_%' OR option_name LIKE 'xagio_%';" --skip-column-names)
if [ -n "$KNOWN_BAD_OPTS" ]; then
    FOUND_7B=1
    bad "Known malicious options (prs_ / xagio_):"
    show_list "$KNOWN_BAD_OPTS"
    if ask "Delete these options?" high; then
        wp db query "DELETE FROM ${PREFIX}options WHERE option_name LIKE 'prs_%' OR option_name LIKE 'xagio_%';"
        while IFS= read -r o; do [ -n "$o" ] && log_db "Deleted option: $o" "Known malicious option prefix"; done <<< "$KNOWN_BAD_OPTS"
        done_msg "deleted"
    else
        log_review_list "$KNOWN_BAD_OPTS" "Known malicious option - NOT deleted"
    fi
fi
[ "$FOUND_7B" = "0" ] && ok "No suspicious options"

sub "7c · Widgets"
BAD_WIDGETS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE option_name LIKE 'widget_%' AND (option_value LIKE '%eval(%' OR option_value LIKE '%base64_decode%' OR option_value LIKE '%String.fromCharCode%' OR option_value LIKE '%document.write(unescape%');" --skip-column-names)
if [ -n "$BAD_WIDGETS" ]; then
    bad "Suspicious code inside widgets (edit in Appearance > Widgets):"
    show_list "$BAD_WIDGETS"
    log_review_list "$BAD_WIDGETS" "Widget contains suspicious code"
else
    ok "Widgets clean"
fi

sub "7d · Post & page content"
INFECTED_POSTS=$(wp db query "SELECT ID FROM ${PREFIX}posts WHERE post_status != 'inherit' AND post_type != 'oembed_cache' AND (post_content LIKE '%eval(%' OR post_content LIKE '%base64_decode%' OR post_content LIKE '%String.fromCharCode%' OR post_content LIKE '%document.write(unescape%' OR (post_content NOT LIKE '%wp-embedded-content%' AND post_content REGEXP '<iframe[^>]+(display:\\s*none|visibility:\\s*hidden|width=[\"\x27]?0|height=[\"\x27]?0)'));" --skip-column-names)
if [ -n "$INFECTED_POSTS" ]; then
    bad "Possible injected code in these posts/pages:"
    for id in $INFECTED_POSTS; do
        TITLE=$(wp post get "$id" --field=post_title)
        echo -e "\n    ${YELLOW}── Post ID $id: $TITLE${NC}"
        wp post get "$id" --field=post_content | grep -vE "(mc-validate\.js|mc_embed_signup|wp-embedded-content)" | grep -E -n -C 2 "(eval\(|base64_decode|String\.fromCharCode|document\.write\(unescape|<iframe)" | sed 's/^/      /' || true
        log_review "Post ID $id ($TITLE)" "Possible injected code in post content"
    done
else
    ok "No injected code in posts/pages"
fi

# ==============================================================================
#  STEP 8: Scheduled tasks
# ==============================================================================
step 8 "Scheduled Tasks" "Server crontab and WordPress cron events."

sub "8a · Server crontab"
CRONTAB_ALL=$(crontab -l 2>/dev/null | grep -vE '^\s*(#|$)' || true)
if [ -n "$CRONTAB_ALL" ]; then
    show_list "$CRONTAB_ALL"
    CRON_BAD=$(echo "$CRONTAB_ALL" | grep -E "ockey|wp-compat|ocbd|oc-helper|base64|curl .*\| *(sh|bash|php)|wget .*\| *(sh|bash|php)|/tmp/" || true)
    if [ -n "$CRON_BAD" ]; then
        bad "Suspicious crontab entries (edit with: crontab -e):"
        show_list "$CRON_BAD"
        log_review_list "$CRON_BAD" "Suspicious Linux crontab entry - remove with crontab -e"
    fi
else
    ok "No server crontab entries"
fi

sub "8b · WordPress cron"
BAD_CRONS=("prs_getAPIKeys" "prs_getBackupSettings" "prs_UpdateCheck" "prs_LicenseCheck" "prs_downloadClickbankData" "prs_getSharedScripts")
for hook in "${BAD_CRONS[@]}"; do
    if wp cron event list --field=hook | grep -qx "$hook"; then
        wp cron event delete "$hook" >/dev/null
        log_db "Deleted WP-Cron event: $hook" "Known malicious hook (auto)"
        done_msg "auto-deleted known malicious cron hook: $hook"
    fi
done

TRUSTED_CRON_REGEX="^(wp_version_check|wp_update_plugins|wp_update_themes|wp_update_user_counts|wp_scheduled_delete|wp_scheduled_auto_draft_delete|delete_expired_transients|wp_privacy_delete_old_export_files|wp_privacy_personal_data_cleanup_requests|recovery_mode_clean_expired_keys|wp_site_health_scheduled_check|publish_future_post|wp_delete_temp_updater_backups|wp_https_detection|do_pings|action_scheduler_run_queue|action_scheduler_run_queue_rucss|patchstack_|rocket_|rocketcdn_|rank_math|gravityforms_|gravitysmtp_|wp_carousel_pro_|acf_|pdm_|puc_cron_check_updates-pdm-|mainwp_child_|wpseo-|imagify_|tribe_common_)"

mapfile -t ALL_HOOKS < <(wp cron event list --fields=hook --format=csv | tail -n +2)
mapfile -t ALL_NEXT  < <(wp cron event list --fields=next_run_relative --format=csv | tail -n +2)
mapfile -t ALL_REC   < <(wp cron event list --fields=recurrence --format=csv | tail -n +2)

FILTERED_HOOKS=()
FILTERED_NEXT=()
FILTERED_REC=()
HIDDEN_COUNT=0
for i in "${!ALL_HOOKS[@]}"; do
    if [[ "${ALL_HOOKS[$i]}" =~ $TRUSTED_CRON_REGEX ]]; then
        HIDDEN_COUNT=$((HIDDEN_COUNT + 1))
    else
        FILTERED_HOOKS+=("${ALL_HOOKS[$i]}")
        FILTERED_NEXT+=("${ALL_NEXT[$i]}")
        FILTERED_REC+=("${ALL_REC[$i]}")
    fi
done

info "$HIDDEN_COUNT trusted core/plugin events hidden."
if [ ${#FILTERED_HOOKS[@]} -gt 0 ]; then
    echo -e "  Unrecognized events:"
    printf "  ${DIM}%-4s  %-45s  %-20s  %-15s${NC}\n" "#" "HOOK" "NEXT RUN" "REPEATS"
    for i in "${!FILTERED_HOOKS[@]}"; do
        printf "  %-4s  %-45s  %-20s  %-15s\n" "$((i + 1))" "${FILTERED_HOOKS[$i]:0:45}" "${FILTERED_NEXT[$i]}" "${FILTERED_REC[$i]}"
    done
    echo
    printf "  ${CYAN}➜${NC} ${BOLD}Numbers to delete, separated by spaces${NC} (Enter = skip): "
    read -r CRON_SELECTIONS < /dev/tty || CRON_SELECTIONS=""
    DELETED_SEL=" "
    if [ -n "$CRON_SELECTIONS" ]; then
        for sel in $CRON_SELECTIONS; do
            if [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "${#FILTERED_HOOKS[@]}" ]; then
                TARGET_HOOK="${FILTERED_HOOKS[$((sel - 1))]}"
                wp cron event delete "$TARGET_HOOK" >/dev/null
                log_db "Deleted WP-Cron event: $TARGET_HOOK" "Selected by you"
                DELETED_SEL+="$sel "
                done_msg "deleted cron event #$sel: $TARGET_HOOK"
            else
                warn "Invalid selection '$sel' skipped."
            fi
        done
    fi
    for i in "${!FILTERED_HOOKS[@]}"; do
        [[ "$DELETED_SEL" == *" $((i + 1)) "* ]] || log_review "WP-Cron event: ${FILTERED_HOOKS[$i]}" "Unrecognized cron event (kept)"
    done
else
    ok "No unrecognized WP-Cron events"
fi

# ==============================================================================
#  STEP 9: Reinstall infected plugins
# ==============================================================================
step 9 "Reinstall Infected Plugins" "Wipe a plugin folder and reinstall a clean copy from WordPress.org."
[ -n "$PLUGINS_FLAGGED" ] && warn "Step 4 flagged these plugins: $PLUGINS_FLAGGED"
if ask "Wipe and reinstall any plugins now?"; then
    while true; do
        printf "  ${CYAN}➜${NC} ${BOLD}Plugin folder name${NC} (Enter = finished): "
        read -r PLUGIN_SLUG < /dev/tty || PLUGIN_SLUG=""
        [ -z "$PLUGIN_SLUG" ] && break
        if [ -d "wp-content/plugins/$PLUGIN_SLUG" ]; then
            remove_path "wp-content/plugins/$PLUGIN_SLUG" "Infected plugin wiped for clean reinstall"
            done_msg "wiped wp-content/plugins/$PLUGIN_SLUG"
            if ask "Reinstall a clean '$PLUGIN_SLUG' from WordPress.org?"; then
                if wp plugin install "$PLUGIN_SLUG" --force --activate --quiet; then
                    log_edited "wp-content/plugins/$PLUGIN_SLUG" "Reinstalled clean copy from WordPress.org"
                    done_msg "$PLUGIN_SLUG reinstalled and activated"
                else
                    bad "Reinstall failed (premium plugin?) - upload a fresh copy manually."
                    log_review "wp-content/plugins/$PLUGIN_SLUG" "Wiped but reinstall FAILED - upload a clean copy manually"
                fi
            else
                log_review "wp-content/plugins/$PLUGIN_SLUG" "Wiped, not reinstalled - reinstall a clean copy if the site needs it"
            fi
        else
            warn "wp-content/plugins/$PLUGIN_SLUG not found."
        fi
    done
fi

# ==============================================================================
#  STEP 10: Lock down & verify
# ==============================================================================
step 10 "Lock Down & Final Verification" "Hardening, password/session reset, cache purge, then a last malware re-check."

sub "10a · Hardening"
wp config set DISALLOW_FILE_EDIT true --raw --quiet
wp config set WP_AUTO_UPDATE_CORE true --raw --quiet
log_edited "wp-config.php" "Set DISALLOW_FILE_EDIT=true and WP_AUTO_UPDATE_CORE=true"
ok "Theme/plugin editor disabled, core auto-updates on"

sub "10b · Passwords, sessions & salts"
echo "  Current administrators:"
wp user list --role=administrator --fields=ID,user_login,user_email,user_registered 2>/dev/null | sed 's/^/    /'
info "These backdoors steal login cookies. Shuffling salts logs EVERYONE out and kills stolen cookies."
if ask "Rotate all admin passwords, end all sessions and shuffle salts? (recommended)"; then
    echo
    echo -e "  ${BLUE}${BOLD}┌─ NEW ADMIN PASSWORDS ─ copy these now (they are NOT saved anywhere) ─┐${NC}"
    for id in $(wp user list --role=administrator --field=ID); do
        wp user session destroy "$id" --all >/dev/null 2>&1 || true
        NEW_PASS=$(openssl rand -base64 18)
        wp user update "$id" --user_pass="$NEW_PASS" >/dev/null
        USER_NAME=$(wp user get "$id" --field=user_login)
        printf "  ${BLUE}│${NC} %-30s ${YELLOW}%s${NC}\n" "$USER_NAME" "$NEW_PASS"
        log_db "Rotated password + ended sessions for admin '$USER_NAME' (ID $id)" "New password shown on screen only"
    done
    echo -e "  ${BLUE}${BOLD}└──────────────────────────────────────────────────────────────────────┘${NC}"
    backup_before_edit "wp-config.php"
    wp config shuffle-salts --quiet
    log_edited "wp-config.php" "Shuffled security keys & salts (all users logged out)"
    done_msg "passwords rotated, sessions ended, salts shuffled"
else
    log_review "Admin passwords / salts" "NOT rotated - stolen cookies may still work"
fi

sub "10c · Caches"
wp transient delete --all --quiet 2>/dev/null || true
wp cache flush --quiet 2>/dev/null || true
log_db "Deleted all transients and flushed object cache" ""
if wp kinsta cache purge >/dev/null 2>&1; then
    ok "Transients, object cache and Kinsta cache purged"
else
    ok "Transients and object cache flushed (purge Kinsta cache in MyKinsta if needed)"
fi

sub "10d · Final re-check"
info "Steps above loaded WordPress many times - checking nothing re-installed itself..."
FINAL_FILES=$( { scan_backdoor_files; scan_clones; } | sed 's#^\./##' | sort -u )
FINAL_OPTS=$(wp db query "SELECT option_name FROM ${PREFIX}options WHERE ${BD_OPT_WHERE};" --skip-column-names 2>/dev/null || true)
FINAL_LOADERS=$(grep -rlE "oc-helper\.php|\\\$_GET\[.ocunlink.\]" wp-content/themes/ --include='*.php' 2>/dev/null || true)
FINAL_FM=$(ls -d wp-content/plugins/wp-file-manager* 2>/dev/null || true)
if [ -z "$FINAL_FILES" ] && [ -z "$FINAL_OPTS" ] && [ -z "$FINAL_LOADERS" ] && [ -z "$FINAL_FM" ]; then
    ok "${BOLD}Final re-check passed - no backdoor files, database entries, loaders or WP File Manager remain.${NC}"
else
    bad "Remnants are still present:"
    [ -n "$FINAL_FILES" ]   && show_list "$FINAL_FILES"
    [ -n "$FINAL_OPTS" ]    && show_list "$(echo "$FINAL_OPTS" | sed 's/^/option: /')"
    [ -n "$FINAL_LOADERS" ] && show_list "$(echo "$FINAL_LOADERS" | sed 's/^/theme loader: /')"
    [ -n "$FINAL_FM" ]      && show_list "$FINAL_FM"
    if ask "Remove these now?" high; then
        if [ -n "$FINAL_OPTS" ]; then
            wp db query "DELETE FROM ${PREFIX}options WHERE ${BD_OPT_WHERE};"
            while IFS= read -r o; do [ -n "$o" ] && log_db "Deleted option: $o" "Backdoor remnant found in final re-check"; done <<< "$FINAL_OPTS"
        fi
        while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "Backdoor remnant found in final re-check"; done <<< "$FINAL_FILES"
        while IFS= read -r f; do [ -n "$f" ] && remove_path "$f" "WP File Manager found in final re-check"; done <<< "$FINAL_FM"
        [ -n "$FINAL_LOADERS" ] && clean_theme_loaders "oc-helper.php"
        warn "Removed. Restart PHP in MyKinsta (Tools > Restart PHP), then run this script once more to confirm."
        log_review "Final re-check" "Remnants re-appeared and were removed - restart PHP and re-run to confirm clean"
    else
        log_review_list "$FINAL_FILES" "Backdoor remnant after cleanup - NOT removed"
    fi
fi

# ==============================================================================
#  SUMMARY
# ==============================================================================
RUN_COMPLETE=1
finalize_report
N_RM=$(grep -c . "$LOG_REMOVED" || true); N_ED=$(grep -c . "$LOG_EDITED" || true)
N_DB=$(grep -c . "$LOG_DB" || true);      N_RV=$(grep -c . "$LOG_REVIEW" || true)

echo
echo -e "${GREEN}${BOLD}  ╔══════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}${BOLD}  ║                        CLEANUP COMPLETE                          ║${NC}"
echo -e "${GREEN}${BOLD}  ╚══════════════════════════════════════════════════════════════════╝${NC}"
printf "    %-28s ${BOLD}%s${NC}\n" "Files/folders removed:" "$N_RM"
printf "    %-28s ${BOLD}%s${NC}\n" "Files edited:" "$N_ED"
printf "    %-28s ${BOLD}%s${NC}\n" "Database changes:" "$N_DB"
if [ "$N_RV" -gt 0 ]; then
    printf "    %-28s ${YELLOW}${BOLD}%s${NC}\n" "Items to check by hand:" "$N_RV"
else
    printf "    %-28s ${GREEN}${BOLD}%s${NC}\n" "Items to check by hand:" "0"
fi
echo
echo -e "    📄 Report:     ${BOLD}$REPORT${NC}"
echo -e "    ${DIM}   View it:   less $REPORT${NC}"
echo -e "    📦 Backup:     $BACKUP_DIR"
echo
echo -e "  ${YELLOW}${BOLD}Still to do by hand:${NC}"
echo -e "    1. MyKinsta → Tools → ${BOLD}Restart PHP${NC} (stops removed malware running from memory)"
echo -e "    2. Change the ${BOLD}database password${NC} in MyKinsta"
echo -e "    3. Rotate any ${BOLD}API keys/tokens${NC} in wp-config.php"
echo -e "    4. Change SFTP/SSH passwords · review MyKinsta users"
[ "$N_RV" -gt 0 ] && echo -e "    5. Work through ${BOLD}section 4${NC} of the report ($N_RV items)"
echo
trap - EXIT
