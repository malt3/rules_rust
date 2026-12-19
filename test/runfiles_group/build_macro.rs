extern crate proc_macro;

#[proc_macro]
pub fn check(input: proc_macro::TokenStream) -> proc_macro::TokenStream {
    input
}
