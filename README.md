# Prognosis Prep

GAMSAT®, Casper® and MMI preparation: Section 1 practice, Section 2 essay themes and prompts, Section 3 science practice and notes, Casper scenarios and MMI stations.

GAMSAT® is a registered trademark of the Australian Council for Educational Research (ACER). Casper® is a trademark of Acuity Insights Inc. Prognosis Prep is an independent study resource and is not affiliated with, sponsored by or endorsed by ACER, GEMPASS or Acuity Insights.

## How it fits together

- `index.html` is the whole website. It holds **no questions or answers**: after a student signs in, it loads the content their account is allowed to see from Supabase.
- Supabase decides access. Rows in `content` are returned only if they are in the free sample or the user has an active subscription. Answer keys are never sent in advance; `check_answer()` returns the correct answer and explanation after the student answers.
- PDFs live in the private `resources` storage bucket and open through 5-minute signed links.

## Setting up the database

Run these in Supabase > SQL Editor, in order:

1. `supabase/setup.sql` (accounts and progress; already done if the site is live)
2. `supabase/paywall.sql` (content, answer keys, subscriptions, storage rules)
3. `supabase/content-seed.sql` (the questions; generated, see below)

Then upload the PDFs to Storage > `resources` (file names must match `content-src/pdfs.json`).

## Private papers

Content whose id starts with `pv-` is only returned to the super user, never to subscribers, and isn't counted in the plan totals. Run `supabase/private-papers.sql` after `paywall.sql` and `payments.sql`. The papers themselves hold questions and answers, so their SQL must never be committed.

## Payments

`supabase/payments.sql` and `supabase/functions/billing/` connect the site to Stripe. Keys are never in this repo: they go in Supabase > Edge Functions > Secrets as `STRIPE_SECRET_KEY` and `STRIPE_WEBHOOK_SECRET`. The webhook address is `<project url>/functions/v1/billing/webhook`. While `PAYMENTS` in `index.html` is `'test'`, only accounts marked `stripe_tester` can pay. Run `node --experimental-strip-types tools/test-billing.mjs` after any change.

## Editing content

The question bank lives in `content-src/*.json`. **These files and `supabase/content-seed.sql` contain every answer, so they must never be committed to a public repository** (they're in `.gitignore`).

1. Edit the JSON files. To change what's free, edit `content-src/free.json`.
2. Run `node tools/make-seed.mjs`.
3. Paste `supabase/content-seed.sql` into the SQL Editor and run it.

## Physics, maths and biology lesson PDFs

The lesson text and questions live in `content-src/physics-lessons/`, `content-src/maths-lessons/` and `content-src/biology-lessons/`. After editing one, run `python3 tools/build-lesson-pdfs.py physics 3` (or `maths 3`, `biology 3`, or no number for all lessons) and upload the new PDF to Storage > `resources`. To add a new PDF, also list it in `content-src/pdfs.json` and re-run `make-seed.mjs`.

## Giving someone access without paying

See the last block of `supabase/paywall.sql`.
