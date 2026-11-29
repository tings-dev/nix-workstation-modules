{ lib, config, ... }:
let
  shares = import ./vm-shares.nix {
    inherit lib;
    definitions = config.shares;
  };
in
{
  options = {
    linkId = lib.mkOption { type = lib.types.ints.between 1 254; };
    cpus = lib.mkOption {
      type = lib.types.ints.between 1 64;
      default = 2;
    };
    memoryMiB = lib.mkOption {
      type = lib.types.ints.between 256 262144;
      default = 3072;
    };
    storageMiB = lib.mkOption {
      type = lib.types.ints.between 512 1048576;
      default = 16384;
    };
    shares = shares.option;
  };
}
