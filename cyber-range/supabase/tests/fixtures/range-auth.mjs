import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import personas from "../../../../supabase/dev-personas.json" with { type: "json" };
import { totp } from "../../../../supabase/tests/fixtures/totp.mjs";

const staff = personas.find((persona) => persona.key === "staff");

function unwrap({ data, error }) {
  if (error) throw new Error(`Supabase Auth failed (${error.status}, ${error.code})`);
  return data;
}

// Only the account belongs to the fixture. The platform owns worker identities,
// challenge discovery, publication, runs and all state derived from them.
export async function seedRangeOperator(
  { status, sql },
  track,
  { account = staff, displayName = "Development Operator", saved, replaceExisting = false } = {},
) {
  assert.match(track, /^[a-z][a-z0-9-]{2,63}$/, "Invalid operator scope");
  assert.match(status.API_URL, /^http:\/\/127\.0\.0\.1:\d+$/);
  const auth = (key) =>
    createClient(status.API_URL, key, {
      auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false },
      global: {
        fetch: (url, init) =>
          fetch(url, { ...init, signal: AbortSignal.timeout(10_000), redirect: "error" }),
      },
    }).auth;
  const admin = auth(status.SECRET_KEY).admin;
  const { email } = account;
  let userId = account.userId;
  const friendlyName = "Ainigma development";
  const freshCredentials = () => ({
    email,
    password: randomBytes(32).toString("hex") + "Ab1!",
  });
  const savedValid =
    saved?.credentials?.email === email &&
    typeof saved.credentials.password === "string" &&
    saved.credentials.password.length > 0 &&
    typeof saved.secret === "string" &&
    saved.secret.length > 0;
  let credentials;
  let secret;
  const existing = userId ? await admin.getUserById(userId) : undefined;
  if (!existing || existing.error?.status === 404) {
    credentials = freshCredentials();
    const { user } = unwrap(
      await admin.createUser({
        id: userId,
        ...credentials,
        email_confirm: true,
        app_metadata: { range_dev_track: track },
      }),
    );
    if (userId) assert.equal(user.id, userId);
    userId = user.id;
  } else {
    // Reuse the known development identity and leave other accounts untouched.
    const { user } = unwrap(existing);
    assert.equal(user.email, email);
    assert.equal(user.app_metadata.range_dev_track, track);
    const registered = sql(
      `select case
        when exists(select from private.range_operators where user_id = :'id' and track_key = :'track' and enabled)
          then 'active'
        when exists(select from private.range_operators where user_id = :'id')
          or exists(select from private.range_audit where action = 'provision_operator' and resource_id = :'id')
          then 'revoked'
        else 'pending'
      end;`,
      { id: userId, track },
    );
    if (registered === "revoked") throw new Error("The development operator was revoked");
    if (registered === "active" && savedValid) {
      ({ credentials, secret } = saved);
    } else {
      if (registered === "active" && !replaceExisting) {
        throw new Error("The development operator already exists");
      }
      credentials = freshCredentials();
      const { factors } = unwrap(await admin.mfa.listFactors({ userId }));
      assert.ok(factors.every((factor) => factor.friendly_name === friendlyName));
      for (const factor of factors) {
        unwrap(await admin.mfa.deleteFactor({ userId, id: factor.id }));
      }
      unwrap(await admin.updateUserById(userId, { password: credentials.password }));
    }
  }
  const client = auth(status.PUBLISHABLE_KEY);
  unwrap(await client.signInWithPassword(credentials));
  try {
    let factorId;
    if (secret) {
      const { totp: factors } = unwrap(await client.mfa.listFactors());
      const matching = factors.filter((factor) => factor.friendly_name === friendlyName);
      assert.equal(matching.length, 1, "Expected the verified development factor");
      factorId = matching[0].id;
    } else {
      const factor = unwrap(await client.mfa.enroll({ factorType: "totp", friendlyName }));
      factorId = factor.id;
      ({ secret } = factor.totp);
    }
    unwrap(await client.mfa.challengeAndVerify({ factorId, code: totp(secret) }));
  } finally {
    unwrap(await client.signOut({ scope: "local" }));
  }
  const assigned = sql(
    `begin;
     set local role ainigma_maintenance;
     select private.register_range_operator(:'user_id', :'track', :'display_name');
     commit;`,
    { user_id: userId, track, display_name: displayName },
  );
  assert.equal(assigned, userId);
  return { credentials, secret };
}
