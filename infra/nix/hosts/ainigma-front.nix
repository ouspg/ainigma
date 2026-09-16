{
  ...
}:
{
  imports = [
    ../modules/base.nix
    ../modules/front.nix
  ];

  networking.hostName = "ainigma-front";

  ainigma.front = {
    enable = true;

    # These are deployment inputs, not defaults to use unchanged. The
    # publishable key is public, but must belong to the staging Supabase
    # project before building the production bundle.
    acmeEmail = "ainigma@nicce.dev";
    publicSupabasePublishableKey = "sb_publishable_r04LXRJ6l7dYTsea97Jn_H_V-Wl5tUR";

    # Replace these with the fixed/private addresses assigned by OpenStack.
    # The front host must never route through the data host's public address.
    supabaseUpstream = "192.168.1.138:8000";
    workerIngressUpstream = "192.168.1.175:31337";
  };
}
