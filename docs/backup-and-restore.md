# Backup and restore (core platform)

## What is backed up

The Supabase organization is on the **Free plan**, which keeps no restorable backups. The
**Nightly backup** workflow (`.github/workflows/nightly-backup.yml`) runs at 02:30 Bangkok time:

- dumps roles, schema and data of **uinmgm-core** (`gsibxpqwdtjjpnlimkvn`) with the Supabase CLI,
- copies the 9 Storage buckets (field-photos, staff-photos, floor-plans, bd-contracts, trn-licences,
  trn-materials, trn-lessons, pc-files, dc-files) if Storage keys are set,
- encrypts everything with `age` to the backup public key and deletes the plain copy,
- keeps the encrypted file as a workflow artifact for 30 days.

The repository is public, so any signed-in GitHub user can download the encrypted file. Only the
holder of the age **private** key can open it. The schema dump is also the complete, current record
of the database, which the migration files in `supabase/migrations` are not on their own.

## Set up (once)

You can reuse the age key pair made for the eGRC backup.

1. In Supabase, project **uinmgm-core**, open **Connect → Session pooler**, copy the connection string
   and put the database password in it (reset it in Project Settings → Database if nobody has it).
2. In GitHub, repository **uinmgmapp.github.io**, open **Settings → Secrets and variables → Actions →
   New repository secret** and add `SUPABASE_DB_URL` (the string from step 1) and
   `BACKUP_AGE_RECIPIENT` (the `age1...` public key).
3. Optional, for uploaded files: in Supabase **Storage → S3 Connection** of uinmgm-core create an
   access key named "nightly-backup" and add `STORAGE_S3_ACCESS_KEY_ID` and
   `STORAGE_S3_SECRET_ACCESS_KEY`. These keys can read and change every Storage file and skip the
   access rules, so keep them only in these secrets and revoke them if they may have leaked.
4. **Actions → Nightly backup → Run workflow** once, and check it ends green.

If a night fails, GitHub emails the repository owner.

## Restore

1. In **Actions → Nightly backup**, open the run and download its artifact.
2. Decrypt: `age -d -i backup-key.txt core-YYYYMMDD-HHMM.tar.gz.age | tar -xzf -`
3. Load into a new Supabase project: `psql "$NEW_DB_URL" -f backup/roles.sql`, then `-f backup/schema.sql`,
   then `psql "$NEW_DB_URL" -c "SET session_replication_role = replica" -f backup/data.sql`.
4. Upload each folder in `backup/storage/` back into a bucket of the same name.
5. Recreate the vault secrets (`bcp_push_secret`, core-to-eGRC signing secret) and the edge
   function secrets, then point a local build at the restored project to check it before switching
   `packages/shared/config.ts`.

Test a restore every quarter into a scratch project, and record the date and result.
