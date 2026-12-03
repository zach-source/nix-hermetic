# Build-time package catalog for SBOM enrichment (name, version, license).
# Inspired by bombon's buildtime-dependencies.nix: walk derivation inputs at
# eval time and discard store context so listing meta does not realise the
# whole build closure. Runtime paths still come from exportReferencesGraph.
{ lib }:
let
  drvOutputs =
    drv: if builtins.hasAttr "outputs" drv then map (output: drv.${output}) drv.outputs else [ drv ];

  drvDeps =
    drv:
    lib.mapAttrsToList (
      _k: v:
      if lib.isDerivation v then
        drvOutputs v
      else if lib.isList v then
        lib.concatMap drvOutputs (lib.filter lib.isDerivation v)
      else
        [ ]
    ) (drv.drvAttrs or { });

  wrap = drv: {
    key = drv.outPath;
    inherit drv;
  };

  buildtimeDerivations =
    drv0:
    builtins.genericClosure {
      startSet = map wrap (drvOutputs drv0);
      operator = item: map wrap (lib.concatLists (drvDeps item.drv));
    };

  toSPDX =
    license:
    if license ? licenseType then
      lib.licenses.toSPDX license
    else if lib.isString license then
      license
    else if license ? spdxId then
      license.spdxId
    else
      "LicenseRef-unknown";

  licenseOf =
    meta:
    if !(meta ? license) then
      null
    else if lib.isList meta.license then
      map toSPDX meta.license
    else
      toSPDX meta.license;

  fields =
    drv:
    let
      meta = drv.meta or { };
    in
    {
      path = drv.outPath;
      name = drv.name or null;
      pname = drv.pname or meta.pname or null;
      version = drv.version or meta.version or null;
      outputName = drv.outputName or null;
      license = licenseOf meta;
      homepage = meta.homepage or null;
      description = meta.description or null;
    };

  # List of package field objects (not an attrset: store paths cannot be attr names).
  catalogFor =
    roots:
    let
      all = lib.flatten (map buildtimeDerivations roots);
      entries = map (item: fields item.drv) all;
    in
    # Drop store context so writing this JSON does not pull the build closure.
    builtins.unsafeDiscardStringContext (builtins.toJSON entries);
in
{
  inherit catalogFor fields;
}
