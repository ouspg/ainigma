# The list of deployment targets for custom VMs
environment:
let
  path = ./deployments + "/${environment}.json";
  inventory =
    if builtins.pathExists path then
      builtins.fromJSON (builtins.readFile path)
    else
      throw "Missing deployments/${environment}.json: generate it with the matching Pulumi stack, then include it in the flake source";
  validIpv4 =
    value:
    builtins.isString value
    && builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+" value != null
    && builtins.all (part: builtins.isInt part && part >= 0 && part <= 255) (
      map builtins.fromJSON (builtins.filter builtins.isString (builtins.split "\\." value))
    );
in
assert builtins.elem environment [ "staging" "production" ];
assert inventory.schemaVersion == 1;
assert inventory.environment == environment;
assert builtins.isString inventory.stack && inventory.stack != "";
assert builtins.all validIpv4 [
  inventory.frontPublicIpv4
  inventory.dataPrivateIpv4
  inventory.workerPrivateIpv4
];
inventory
