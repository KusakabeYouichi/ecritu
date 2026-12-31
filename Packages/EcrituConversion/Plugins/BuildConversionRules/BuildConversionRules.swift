import Foundation
import PackagePlugin

// 変換の規則の表(Rules/*.tsv)を、ビルドのたびに調べて 1 つのバイナリにする(表のデータ化。4256)。
// 中身の検査と書き出しは Tools/build_conversion_rules.py。書き間違いがあればここで失敗して、ビルドが止まる
@main
struct BuildConversionRules: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let rules = context.package.directory.appending("Rules")
        let tool = context.package.directory.appending(["Tools", "build_conversion_rules.py"])
        let output = context.pluginWorkDirectory
        let tables = try FileManager.default.contentsOfDirectory(atPath: rules.string)
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map { rules.appending($0) }
        return [
            .buildCommand(
                displayName: "変換の規則の表を作る",
                executable: Path("/usr/bin/python3"),
                arguments: ["-I", tool.string, rules.string, output.string],
                inputFiles: tables + [tool],
                outputFiles: [output.appending("ConversionRules.bin"), output.appending("ConversionRuleTables.swift")]
            )
        ]
    }
}
