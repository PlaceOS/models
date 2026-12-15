-- +micrate Up
-- SQL in section 'Up' is executed when this migration is applied

-- ---------------------------------------------------------------------------
-- Self service: the portal where administrators sign up for PlaceOS.
-- ---------------------------------------------------------------------------

-- A person signed in to the self service portal with a corporate Google or
-- Microsoft account. Identified by the provider's stable subject, never email.
CREATE TABLE IF NOT EXISTS "self_service_accounts" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  provider TEXT NOT NULL,
  -- Google `sub`, or Microsoft `tid:oid`
  subject TEXT NOT NULL,
  -- Google Workspace `hd`, or Microsoft `tid`
  provider_tenant TEXT,
  email TEXT NOT NULL,
  email_domain TEXT NOT NULL,
  name TEXT NOT NULL DEFAULT '',
  state TEXT NOT NULL DEFAULT 'unverified',

  -- email confirmation, only the SHA256 digest of the token is stored
  verification_digest TEXT,
  verification_expires_at TIMESTAMPTZ,
  verification_sent_at TIMESTAMPTZ,
  verified_at TIMESTAMPTZ,

  organisation_id UUID REFERENCES "organisations"(id) ON DELETE SET NULL,
  user_id TEXT REFERENCES "user"(id) ON DELETE SET NULL,
  -- user id of the administrator who approved or rejected a request to join
  reviewed_by TEXT,
  reviewed_at TIMESTAMPTZ,

  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT self_service_accounts_provider_check CHECK (provider IN ('google', 'microsoft')),
  CONSTRAINT self_service_accounts_state_check
    CHECK (state IN ('unverified', 'pending', 'active', 'rejected'))
);

CREATE UNIQUE INDEX IF NOT EXISTS self_service_accounts_identity_idx
  ON "self_service_accounts" (provider, subject);
CREATE UNIQUE INDEX IF NOT EXISTS self_service_accounts_verification_idx
  ON "self_service_accounts" (verification_digest) WHERE verification_digest IS NOT NULL;
CREATE INDEX IF NOT EXISTS self_service_accounts_organisation_idx
  ON "self_service_accounts" (organisation_id, state);
CREATE INDEX IF NOT EXISTS self_service_accounts_email_domain_idx
  ON "self_service_accounts" (email_domain);

-- Tenant slugs (`acme-com-au` for `acme.com.au`) and the email domain they
-- were derived from. Rows outlive their organisation so a slug is never reused.
CREATE TABLE IF NOT EXISTS "organisation_slugs" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  slug TEXT NOT NULL,
  email_domain TEXT,
  organisation_id UUID REFERENCES "organisations"(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS organisation_slugs_slug_idx
  ON "organisation_slugs" (slug);
CREATE UNIQUE INDEX IF NOT EXISTS organisation_slugs_email_domain_idx
  ON "organisation_slugs" (email_domain) WHERE email_domain IS NOT NULL;
CREATE INDEX IF NOT EXISTS organisation_slugs_organisation_idx
  ON "organisation_slugs" (organisation_id);

-- A customer's own hostname, served through Cloudflare for SaaS.
-- The authority for the hostname is only created once the domain is active.
CREATE TABLE IF NOT EXISTS "custom_domains" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  organisation_id UUID NOT NULL REFERENCES "organisations"(id) ON DELETE CASCADE,
  hostname TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'pending_dns',
  -- `http` once the CNAME is in place, `txt` to pre-validate a live hostname
  validation_method TEXT NOT NULL DEFAULT 'http',
  cloudflare_hostname_id TEXT,
  -- TXT records the customer must add when pre-validating
  validation_records JSONB NOT NULL DEFAULT '[]',
  authority_id TEXT REFERENCES "authority"(id) ON DELETE SET NULL,
  last_error TEXT,
  last_checked_at TIMESTAMPTZ,
  state_changed_at TIMESTAMPTZ,
  activated_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT custom_domains_state_check
    CHECK (state IN ('pending_dns', 'pending_tls', 'active', 'failed')),
  CONSTRAINT custom_domains_validation_method_check
    CHECK (validation_method IN ('http', 'txt'))
);

CREATE UNIQUE INDEX IF NOT EXISTS custom_domains_organisation_hostname_idx
  ON "custom_domains" (organisation_id, hostname);
-- a hostname can only be verified by one organisation
CREATE UNIQUE INDEX IF NOT EXISTS custom_domains_verified_hostname_idx
  ON "custom_domains" (hostname) WHERE state IN ('pending_tls', 'active');
CREATE INDEX IF NOT EXISTS custom_domains_state_idx
  ON "custom_domains" (state);

-- ---------------------------------------------------------------------------
-- Billing
-- ---------------------------------------------------------------------------

-- PlaceOS features an organisation can enable and be billed for, i.e. signage.
CREATE TABLE IF NOT EXISTS "billing_features" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  key TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  -- what is counted to bill this feature unless a price says otherwise
  default_metric TEXT NOT NULL,
  -- offered in the self service portal
  self_service BOOLEAN NOT NULL DEFAULT FALSE,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS billing_features_key_idx ON "billing_features" (key);

CREATE TABLE IF NOT EXISTS "organisation_features" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  organisation_id UUID NOT NULL REFERENCES "organisations"(id) ON DELETE CASCADE,
  feature_id UUID NOT NULL REFERENCES "billing_features"(id) ON DELETE RESTRICT,
  enabled BOOLEAN NOT NULL DEFAULT TRUE,
  enabled_at TIMESTAMPTZ,
  disabled_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS organisation_features_unique_idx
  ON "organisation_features" (organisation_id, feature_id);

-- Prices. A row without an organisation is the default price for a feature;
-- a row with one overrides the default for that organisation.
--   per_unit: (quantity - free_quantity) * unit_amount
--   discount: the default price, reduced by discount_percent
--   fixed:    fixed_amount each period, whatever the usage
-- Amounts are in the currency's minor unit (cents).
CREATE TABLE IF NOT EXISTS "billing_prices" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  feature_id UUID NOT NULL REFERENCES "billing_features"(id) ON DELETE RESTRICT,
  organisation_id UUID REFERENCES "organisations"(id) ON DELETE CASCADE,
  metric TEXT NOT NULL,
  currency TEXT NOT NULL,
  mode TEXT NOT NULL DEFAULT 'per_unit',
  unit_amount BIGINT,
  discount_percent INTEGER,
  fixed_amount BIGINT,
  -- NULL on an override inherits the default price's free quantity
  free_quantity INTEGER,
  -- invoice line text
  description TEXT NOT NULL DEFAULT '',
  valid_from TIMESTAMPTZ,
  valid_until TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT billing_prices_mode_check CHECK (mode IN ('per_unit', 'discount', 'fixed')),
  CONSTRAINT billing_prices_default_mode_check
    CHECK (organisation_id IS NOT NULL OR (mode = 'per_unit' AND free_quantity IS NOT NULL)),
  CONSTRAINT billing_prices_amounts_check CHECK (
    (mode = 'per_unit' AND unit_amount IS NOT NULL AND unit_amount >= 0) OR
    (mode = 'discount' AND discount_percent IS NOT NULL AND discount_percent BETWEEN 0 AND 100) OR
    (mode = 'fixed' AND fixed_amount IS NOT NULL AND fixed_amount >= 0)
  ),
  CONSTRAINT billing_prices_free_quantity_check CHECK (free_quantity IS NULL OR free_quantity >= 0),
  CONSTRAINT billing_prices_validity_check
    CHECK (valid_from IS NULL OR valid_until IS NULL OR valid_from < valid_until)
);

CREATE INDEX IF NOT EXISTS billing_prices_lookup_idx
  ON "billing_prices" (feature_id, organisation_id);

-- How an organisation pays. `direct` organisations are invoiced by PlaceOS
-- outside this system and are skipped by automated billing.
CREATE TABLE IF NOT EXISTS "billing_accounts" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  organisation_id UUID NOT NULL REFERENCES "organisations"(id) ON DELETE CASCADE,
  billing_mode TEXT NOT NULL DEFAULT 'card',
  status TEXT NOT NULL DEFAULT 'incomplete',
  currency TEXT NOT NULL,
  billing_email TEXT,
  stripe_customer_id TEXT,
  card_brand TEXT,
  card_last4 TEXT,
  card_exp_month INTEGER,
  card_exp_year INTEGER,
  trial_ends_at TIMESTAMPTZ,
  next_invoice_at TIMESTAMPTZ,
  past_due_since TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT billing_accounts_mode_check CHECK (billing_mode IN ('card', 'direct')),
  CONSTRAINT billing_accounts_status_check CHECK (status IN ('incomplete', 'active', 'past_due'))
);

CREATE UNIQUE INDEX IF NOT EXISTS billing_accounts_organisation_idx
  ON "billing_accounts" (organisation_id);
CREATE UNIQUE INDEX IF NOT EXISTS billing_accounts_stripe_customer_idx
  ON "billing_accounts" (stripe_customer_id) WHERE stripe_customer_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS billing_accounts_next_invoice_idx
  ON "billing_accounts" (next_invoice_at) WHERE billing_mode = 'card';

-- Daily usage counts, so a period is billed on its peak.
CREATE TABLE IF NOT EXISTS "billing_usage_snapshots" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  organisation_id UUID NOT NULL REFERENCES "organisations"(id) ON DELETE CASCADE,
  metric TEXT NOT NULL,
  quantity INTEGER NOT NULL,
  -- start of the UTC day the count was taken
  recorded_on TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT billing_usage_snapshots_quantity_check CHECK (quantity >= 0)
);

CREATE UNIQUE INDEX IF NOT EXISTS billing_usage_snapshots_unique_idx
  ON "billing_usage_snapshots" (organisation_id, metric, recorded_on);

-- One invoice per organisation and billing period. `state` tracks our own
-- progress creating it in Stripe (so a failed run resumes), `stripe_status`
-- mirrors the invoice status in Stripe.
CREATE TABLE IF NOT EXISTS "billing_invoices" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  organisation_id UUID NOT NULL REFERENCES "organisations"(id) ON DELETE RESTRICT,
  period_start TIMESTAMPTZ NOT NULL,
  period_end TIMESTAMPTZ NOT NULL,
  currency TEXT NOT NULL,
  -- frozen line items: [{feature, metric, description, quantity, free_quantity, unit_amount, amount}]
  lines JSONB NOT NULL DEFAULT '[]',
  subtotal BIGINT NOT NULL DEFAULT 0,
  state TEXT NOT NULL DEFAULT 'computed',
  stripe_invoice_id TEXT,
  stripe_status TEXT,
  hosted_invoice_url TEXT,
  invoice_pdf TEXT,
  amount_due BIGINT,
  amount_paid BIGINT,
  tax BIGINT,
  due_at TIMESTAMPTZ,
  paid_at TIMESTAMPTZ,
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_payment_attempt_at TIMESTAMPTZ,
  last_error TEXT,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL,

  CONSTRAINT billing_invoices_period_check CHECK (period_start < period_end),
  CONSTRAINT billing_invoices_state_check
    CHECK (state IN ('computed', 'created', 'finalized', 'skipped'))
);

CREATE UNIQUE INDEX IF NOT EXISTS billing_invoices_period_idx
  ON "billing_invoices" (organisation_id, period_start);
CREATE UNIQUE INDEX IF NOT EXISTS billing_invoices_stripe_idx
  ON "billing_invoices" (stripe_invoice_id) WHERE stripe_invoice_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS billing_invoices_open_idx
  ON "billing_invoices" (stripe_status) WHERE stripe_status = 'open';

-- Stripe webhook events already processed.
CREATE TABLE IF NOT EXISTS "billing_events" (
  id UUID PRIMARY KEY DEFAULT uuidv7(),
  stripe_event_id TEXT NOT NULL,
  event_type TEXT NOT NULL,
  processed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS billing_events_stripe_event_idx
  ON "billing_events" (stripe_event_id);

-- +micrate Down
-- SQL section 'Down' is executed when this migration is rolled back

DROP TABLE IF EXISTS "billing_events";
DROP TABLE IF EXISTS "billing_invoices";
DROP TABLE IF EXISTS "billing_usage_snapshots";
DROP TABLE IF EXISTS "billing_accounts";
DROP TABLE IF EXISTS "billing_prices";
DROP TABLE IF EXISTS "organisation_features";
DROP TABLE IF EXISTS "billing_features";
DROP TABLE IF EXISTS "custom_domains";
DROP TABLE IF EXISTS "organisation_slugs";
DROP TABLE IF EXISTS "self_service_accounts";
