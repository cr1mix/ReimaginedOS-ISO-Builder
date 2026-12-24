fn main() {
    ros_build::app_resources("assets/shell.ico", "ReimaginedOS Shell", "reimaginedos_shell.exe");
    let cfg = slint_build::CompilerConfiguration::new().with_style("material-dark".into());
    slint_build::compile_with_config("ui/shell.slint", cfg).expect("slint");
}
