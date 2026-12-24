# uinmgm workplace (core)

The employee portal, the field app and, later, the IT, procurement and business
development platforms. eGRC stays in its own repository and Supabase project and
will receive only signed events from here (phase 2).

Architecture and roadmap: the Claude Doc "Employee portal, field app and platforms:
architecture and roadmap".

## What is here (phase 1)

| Path | Served at | What it is |
|---|---|---|
| `apps/index.html`, `apps/portal/` | `/` | Portal: sign-in, app tiles, profile, two-step sign-in setup |
| `apps/field/` | `/field/` | Field PWA: check in and out (GPS or site code), leave requests, supervisor approvals. Works offline |
| `apps/admin/` | `/admin/` | Admin: employees, roles, units, sites, invitations (needs two-step sign-in) |
| `packages/shared/` | | Supabase client, sign-in and MFA screens, Thai and English text, styles |
| `supabase/migrations/` | | Database for the core project `uinmgm-core` (Singapore) |
| `supabase/functions/core-invite/` | | Sends invitation emails; callable by admins with MFA only |

## How the database is protected

- Tables live in schemas the Data API does not expose (`people`, `ops`, `audit`, `outbox`, `app`).
- The apps read through views in `public` that keep each table's row rules: people see their own
  records, supervisors see their direct reports, admins see everything.
- All writes go through database functions (`punch`, `request_leave`, `decide_leave`, `admin_*`) that
  check who is calling. Nobody can write to a table directly.
- Approving leave, voiding an entry and every admin change need two-step sign-in (MFA).
- Changes to employees, access, sites, leave decisions and voided entries are copied to a hash-chained
  audit log that nobody can edit.
- The field app keeps a queue on the phone. Each entry has its own id, so sending it twice stores it once.
  Entries are sent only while the same person is signed in.

## Run it

```
npm ci
npm run build      # type check and build into dist/
npm run preview    # serve dist/ on http://localhost:4173
```

## First-time setup (once)

1. Supabase → project `uinmgm-core` → Authentication → Sign In / Providers: turn off **Allow new users to sign up**.
2. Authentication → URL Configuration: Site URL `https://uinmgmapp.github.io/`, and add
   `https://uinmgmapp.github.io/**` to Redirect URLs.
3. Authentication → Users → Add user → Send invitation, to the owner's own work email.
4. Open the portal, set a password, set up the authenticator app. The first person who signs in with
   two-step sign-in becomes the owner and admin.
5. Before inviting the team, add a mail service under Authentication → Emails → SMTP Settings.
   The built-in sender only sends a few emails an hour.

## Publish

GitHub Pages on the free plan needs a public repository. When ready: Settings → General → Change
visibility → Public, then Settings → Pages → Source: **GitHub Actions**. The workflow publishes `dist/`
on every push to `main`. The code holds no data or secret keys.
