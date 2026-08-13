fn main() {
    use std::io::IsTerminal;
    let args: Vec<String> = std::env::args().skip(1).collect();
    let code =
        if args.is_empty() && std::io::stdin().is_terminal() && std::io::stdout().is_terminal() {
            bedit::tui::main()
        } else {
            bedit::cli::main(args)
        };
    std::process::exit(code);
}
