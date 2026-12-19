fn main() {
    build_macro::check!(middle::check());
    println!("Resolved transitive Rust runfile");
}
