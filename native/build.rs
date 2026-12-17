fn main() {
    slint_build::compile("ui/app.slint").unwrap();
    // the launcher's version, from package.json, for What's new
    let pkg = std::fs::read_to_string("../package.json").unwrap_or_default();
    let v = pkg.split("\"version\"").nth(1).and_then(|r| r.split('"').nth(1)).unwrap_or("0.0.0");
    println!("cargo:rustc-env=CARGO_PKG_VERSION_LAUNCHER={v}");
    println!("cargo:rerun-if-changed=../package.json");
}
