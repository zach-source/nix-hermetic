{ lib }:
let
  # A path component of ".." would let a test hash files outside its root.
  componentsOk =
    rel:
    let
      parts = lib.splitString "/" rel;
    in
    rel != "" && !(lib.hasPrefix "/" rel) && !(lib.elem ".." parts) && !(lib.elem "" parts);
in
{
  # Keep the derivation hash tied to exactly the files a test names.
  # `files = null` keeps the whole tree; that still reruns on unrelated edits.
  filterSource =
    src: files:
    if !lib.isPath src then
      throw "nix-hermetic: src must be a filesystem path (for example ./.), not a string."
    else if files == null then
      src
    else if files == [ ] then
      throw "nix-hermetic: files is empty. Pass null to use the whole tree, or name at least one file."
    else
      let
        roots = map (
          rel:
          let
            cleaned = lib.removePrefix "./" rel;
            target = src + "/${cleaned}";
          in
          if !componentsOk cleaned then
            throw "nix-hermetic: files entry '${rel}' must be a relative path under src."
          else if !builtins.pathExists target then
            throw "nix-hermetic: files entry '${rel}' does not exist under ${toString src}."
          else
            target
        ) files;
      in
      lib.fileset.toSource {
        root = src;
        fileset = lib.fileset.unions roots;
      };
}
