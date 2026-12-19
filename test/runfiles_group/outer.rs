#[test]
fn reads_projected_child() {
    let r = runfiles::Runfiles::create().unwrap();
    let child = runfiles::rlocation!(r, "rules_rust/test/runfiles_group/extra/data.py").unwrap();
    assert!(child.is_file());
}
