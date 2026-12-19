pub fn check() {
    let r = runfiles::Runfiles::create().unwrap();
    let file = runfiles::rlocation!(r, "rules_rust/test/runfiles_group/runtime.txt").unwrap();
    assert_eq!(std::fs::read_to_string(file).unwrap().trim(), include_str!("compile.txt").trim());
}
