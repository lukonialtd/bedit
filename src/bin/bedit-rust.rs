fn main() {
    std::process::exit(bedit::cli::main(std::env::args().skip(1).collect()));
}
