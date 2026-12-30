import Testing

@testable import BracketCore

struct LocalizationTests {
    @Test(arguments: [
        ("es", "Debe ser una cadena, no un número.", "Quita la coma después del último elemento.", "Quitar coma"),
        ("de", "Muss eine Zeichenfolge sein, nicht eine Zahl.", "Entferne das Komma nach dem letzten Element.", "Komma entfernen"),
        ("fr", "Doit être une chaîne, pas un nombre.", "Retirez la virgule après le dernier élément.", "Retirer la virgule"),
        ("ja", "数値ではなく文字列である必要があります。", "最後の項目の後のカンマを削除してください。", "カンマを削除"),
        ("zh-Hans", "必须为 字符串，而不是 数字。", "请移除最后一个项目后的逗号。", "移除逗号"),
    ])
    func localizedDiagnostics(_ language: String, _ typeMessage: String, _ parserMessage: String, _ fixTitle: String) async throws {
        try await CoreStrings.$language.withValue(language) {
            let problem = try #require(try await validate("1", with: #"{"type":"string"}"#).first)
            #expect(problem.message == typeMessage)
            #expect(problem.rule?.keyword == "type")
            #expect(problem.rule?.pointer == "/type")
            #expect(problem.range == 0..<1)

            let error = #expect(throws: JSONSyntaxError.self) { try tree("[1,]") }
            #expect(error?.message == parserMessage)
            #expect(error?.range == 2..<3)
            #expect(error?.line == 1)
            #expect(error?.column == 3)
            #expect(error?.fix?.title == fixTitle)
            #expect(error?.fix?.edit.replacement == "")
        }
    }

    @Test func preservesRawValuesAndDeduplication() async throws {
        let schema = #"{"allOf":[{"required":["key%1$@"]},{"required":["key%1$@"]}]}"#
        let english = try await CoreStrings.$language.withValue("en") { try await validate("{}", with: schema) }
        let french = try await CoreStrings.$language.withValue("fr") { try await validate("{}", with: schema) }
        #expect(french.map(\.range) == english.map(\.range))
        #expect(french.map(\.rule) == english.map(\.rule))
        #expect(french.map(\.message) == ["Il manque “key%1$@”."])
    }
}
