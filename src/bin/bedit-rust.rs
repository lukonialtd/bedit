fn main() {
    use std::io::IsTerminal;
    let args: Vec<String> = std::env::args().skip(1).collect();
    if matches!(args.as_slice(), [arg] if arg == "--version" || arg == "-V") {
        println!("bedit {}", env!("CARGO_PKG_VERSION"));
        return;
    }
    let code =
        if args.is_empty() && std::io::stdin().is_terminal() && std::io::stdout().is_terminal() {
            bedit::tui::main()
        } else {
            bedit::cli::main(args)
        };
    std::process::exit(code);
}
