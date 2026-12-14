# PDM-Cleanup

WordPress malware cleanup script for Kinsta / WP-CLI environments. It scans files and the database for known backdoor families (OC Backdoor / "WP Compatibility Loader"), asks before every change (or auto-fixes confirmed malware in Express mode), quarantines everything it removes, and writes a full report.

## Requirements

- SSH access to the site (Kinsta)
- WP-CLI available on the server (`wp` command)
- Run as a user who can read/write the site files in `~/public`

## Option A — Download directly from this repo (recommended)

No SFTP step needed. From your SSH session on the site:

```bash
cd ~ && curl -fsSL https://raw.githubusercontent.com/Max-Lythgoe/PDM-Cleanup/main/pdm-cleanup.sh -o pdm-cleanup.sh && sed -i 's/\r$//' ~/pdm-cleanup.sh && chmod +x ~/pdm-cleanup.sh && cd ~/public && ~/pdm-cleanup.sh
```

Always pulls the latest version from `main`. To update later, just re-run the same command (it overwrites `~/pdm-cleanup.sh`).

## Option B — Upload via SFTP

1. Connect to the site over SFTP.
2. Upload `pdm-cleanup.sh` into the user's home folder (the folder above `public`, usually `~`).
3. In the SSH session, run:

```bash
sed -i 's/\r$//' ~/pdm-cleanup.sh && chmod +x ~/pdm-cleanup.sh && cd ~/public && ~/pdm-cleanup.sh
```

> `sed -i 's/\r$//'` strips Windows line endings, `chmod +x` makes it executable, and `cd ~/public` puts you in the WordPress root where WP-CLI expects to run.

## What it does

- Walks through 10 steps, asking `y/N` before each fix
- **Express mode**: auto-fixes confirmed malware, still asks about judgement calls
- Saves everything removed to `~/cleanup_backups_<date>/quarantine/` and a full report to `~/cleanup_backups_<date>/CLEANUP_REPORT.txt`
- Dumps the database to `pre_clean_db.sql` and backs up `wp-config.php` before making changes

## After the script finishes

The report lists manual follow-ups the script can't do:

- MyKinsta → Tools → **Restart PHP** (clears OPcache so removed malware stops running from memory)
- Change the database password in MyKinsta
- Rotate any API keys / tokens in `wp-config.php`
- Change SFTP/SSH passwords and review MyKinsta user access
- Work through section 4 of the report (flagged-but-unchanged items)
- Delete the backup folder once the site is confirmed clean (it contains the malware as inert data)
