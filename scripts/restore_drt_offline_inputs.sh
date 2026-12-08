#!/usr/bin/env bash
# Reinstall verified build inputs from the persistent course disk after migration.
set -euo pipefail
cd "$(dirname "$0")/.."
tree=$(cat "${1:?prepared source directory}/tree")
cache=$tree/repocache
mkdir -p "$cache" "$tree/distdir"
while read -r expected file; do
    printf '%s  %s\n' "$expected" "setup/$file" | sha256sum -c -
    case "$file" in
      boost-1.89.0-course-verified.tgz)
          where="$cache/content_addressable/sha256/$expected"
          mkdir -p "$where"
          cp "setup/$file" "$where/file" ;;
      hw2-drt-wheel-run-v1.tgz)
          tar xzf "setup/$file" -C "$cache" content_addressable ;;
      *) tar xf "setup/$file" -C "$cache" ;;
    esac
done <<'ARCHIVES'
58b5f1f1bed8b439aaaf62cfa6e18ee8cfa119f4030741ba1c54dca84a9f68ef hw2-drt-bcr-bootstrap-v1.tar
8b42d4a97fb5000f395f8c51f007445a6ea7530cfa95b48edeca41db8bdc9a7c hw2-drt-pinned-root-deps-v1.tar
6fdd9d8414141c67274f078ecae835248c3085226ee3fd6f13065ff63497dc85 hw2-drt-core-archives-v1.tar
22449a2278fdb4065ae38b7ae14961cecb201da7c852664963a3cc62746ed881 hw2-drt-rest-archives-v1.tar
7acb3773451b728740c5e3556ebe75b8a28d42819ce471907f2209dffd5b32c7 hw2-drt-toolchain-stage-v1.tar
85ae8a4830c5e99077fd96018cad3349d5b85c684ebe65bcd13cde8d14ec0907 hw2-drt-ext-bootstrap-v1.tar
9de758db755e8330a01d995b0a24d09798048400ac25c03fc5ea9be364b13c93 boost-1.89.0-course-verified.tgz
e1ec8c94f183faea6211c8b0df6499c657c6f26351527cc1798c1a52538bceb0 hw2-drt-buf-inputs-v1.tgz
b7f28a11cf7ad8b25e1c7448bfc5e8dc4cda7df2e42cb28d5f21460c6b5f92a1 hw2-drt-py-bats-v1.tar
b8908def81b90a5d97051f2c43f038f2bde871e04323e92ef66702501db9dec5 hw2-drt-wheel-run-v1.tgz
6c5d82fc38d34e97b84db59bce0f90b302d534a5dcbb6c21bd7e20a476365fde hw2-drt-linux-sysroot-v1.tar
ea3e804b5e02b01af6707ff410f5ea04cabd9710ef7326afd37ba423cd0145b1 hw2-drt-gnulib-v1.tar
ARCHIVES
for pin in qt orfs; do
    tar xzf "$cache/hw2-drt-$pin-pin-v1.tar.gz" -C "$tree"
done
cp -n "$cache/distdir/"* "$tree/distdir/"
