# OpenAI-compatible endpoints

An administrator approves API bases on the host and provisions OpenAI and compatible API keys in the range project's Supabase Vault. The owner selects a profile and display name in **Models & harnesses**. Each profile can have one saved endpoint, identified by `compatible-` followed by the profile ID. The browser receives the approved addresses and model IDs. Only the trusted provider client receives a key for a request.

## Set up the host

1. Set `RANGE_CATALOG_OWNER` to the operator's user UUID. Use a separate private, persistent directory for that owner. Give the API service account ownership, with mode `0700` on the directory and `0600` on its files. Use local storage that supports file locking and atomic renames. Only one API process can manage a directory at a time.
2. Set `RANGE_COMPATIBLE_FILE` to the absolute path of the profile JSON in that directory. Use the same UUID as `RANGE_CATALOG_OWNER`. For example, a host with one approved service can use the following configuration.

```json
{
  "owner": "944cadd6-2b0a-45e8-90d5-052d7481a61f",
  "profiles": [
    {
      "id": "research",
      "base_url": "https://models.example.org/v1",
      "efforts": {
        "org/Model-V1": ["low", "high"]
      }
    }
  ]
}
```

The API reads the profile configuration at startup. Leave `RANGE_COMPATIBLE_FILE` unset to disable this integration. The JSON file can contain up to eight profiles and 256 KiB. IDs allow up to 32 lowercase letters, digits, dots, underscores or hyphens, starting with a letter or digit.

Keep each profile ID bound to one provider and base URL for its lifetime. Give a replacement service a new ID so that pending evaluations cannot send requests to a different destination. Disconnecting a provider stops access for its pending trials.

Choose a canonical HTTPS base that includes any API prefix, up to 512 characters. Omit a trailing slash, user information, query and fragment. For an authenticated local service, use a literal loopback address and explicit non-default port such as `http://127.0.0.1:8080/v1` or `http://[::1]:8080/v1`. Every profile requires a key. The HTTP client bypasses environment proxies, rejects redirects and never retries a billable request.

## Provision and rotate keys

Complete [local registration](../../infra/dev/README.md#range) and enable the catalog operator first. From the repository root in `nix develop .#range`, set `RANGE_CATALOG_OWNER` and `RANGE_COMPATIBLE_FILE`. Run `vp run range:provider:key research` with the key supplied on standard input by a private pipe. Use `vp run range:provider:key research --rotate` for a replacement. The command accepts 1–4096 printable, non-space ASCII bytes with an optional final newline. Never type the key into a command argument or put it in the profile.

The local launcher retrieves the restricted database login from Vault. A separately managed host can supply that login through the [API environment](README.md#running-locally) and run `ainigma-range-api vault-compatible research` directly. Use the same login and operator for provisioning and serving. The first successful write binds the login to the operator. Each key is bound to the exact approved URL. A repeated installation of the same key is safe. A conflicting key requires explicit rotation.

To upgrade an old profile, stop the old API, verify the owner and destination and remove the `api_key_file` property from the metadata. Feed the original private file to the provisioning command on standard input. For example, use `vp run range:provider:key research < /private/path/research.key`. A successful command confirms a matching value in Vault. Only then retire the matching plaintext copy and rotate any key that was exposed. On failure, keep the original safe and resolve the conflict before retrying. The API rejects old key-file configuration.

## Manage and recover

Save or refresh to discover models through `GET {base_url}/models`. Each successful response replaces that endpoint's previous list. A failed discovery keeps the last successful list. The service accepts up to 256 unique IDs per profile matching `^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$`. An unsupported ID or duplicate invalidates the response. The optional `efforts` map declares reasoning settings for exact model IDs. Each list may contain up to 16 distinct values matching `^[a-z0-9][a-z0-9_-]{0,31}$`. The API sends `reasoning_effort` only when explicitly selected.

Inference uses a single non-streaming `POST {base_url}/chat/completions` for a discovered model. The API allows four concurrent provider requests, a three-second connection timeout and an eleven-second total request timeout. Each response is capped at 512 KiB. The provider client caps prompts at 32 KiB. The evaluation API accepts up to 15,000 prompt bytes within its 16 KiB JSON body limit. The request asks for at most 2,048 completion tokens and accepts up to 16 KiB of text. Missing token measurements remain unknown. A provider rate limit returns HTTP 429. A malformed response or upstream failure returns HTTP 503 without the upstream body.

The API owns `endpoints.json` and reserves `.endpoints.json.tmp` for atomic replacement. Keep those names free. The saved state binds each selection to its owner, profile ID and exact base. Remove an endpoint before changing its approved base or deleting its profile. Removal disables new inference through that selection and preserves its encrypted key in Vault. Discovery and inference retrieve the current key for each request. Rotation takes effect without a restart.

An interrupted save may already have taken effect. Reload the catalog before retrying. If another change won a race, reload and reapply the intended change. If startup reports an invalid profile or state, check ownership, permissions and the configured UUID. If discovery fails, verify the login, operator entitlement, Vault access and key provisioning. Restore the matching profile or a known-good state backup if necessary. The API refuses to silently rebind an existing selection to another address or owner.
