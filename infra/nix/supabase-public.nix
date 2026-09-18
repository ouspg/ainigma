# Read only literal settings. Never decrypt during evaluation
# or import the entire dotenv document into a build environment.
environment:
let
  path = ./. + "/supabase.${environment}.env";
  lines = builtins.filter builtins.isString (builtins.split "\n" (builtins.readFile path));
  setting = key: pattern:
    let
      matches = builtins.filter (value: value != null) (
        map (line: builtins.match "${key}=(.*)" line) lines
      );
      value = if builtins.length matches == 1 then builtins.head (builtins.head matches) else "";
    in
    if builtins.match pattern value != null then value
    else throw "supabase.${environment}.env must contain exactly one valid, unquoted plaintext ${key}";
in
assert builtins.elem environment [ "staging" "production" ];
{
  acmeEmail = setting "CERTBOT_EMAIL" "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+";
  publicSupabasePublishableKey = setting "SUPABASE_PUBLISHABLE_KEY" "sb_publishable_[A-Za-z0-9_-]+";
}
