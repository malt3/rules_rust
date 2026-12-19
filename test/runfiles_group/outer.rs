#[test]
fn reads_projected_child() {
    let r = runfiles::Runfiles::create().unwrap();
    // The manifest lists only the directory when it masks its own child.
    let dir = runfiles::rlocation!(r, "rules_rust/test/runfiles_group/extra").unwrap();
    let child = std::fs::read(dir.join("data.py")).unwrap();
    assert!(!child.is_empty());
}
