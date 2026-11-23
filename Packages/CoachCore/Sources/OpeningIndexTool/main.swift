import CoachCore
import Foundation

/// Builds the opening position index bundled with CoachCore.
///
/// Usage: swift run OpeningIndexTool <output.json>
let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: OpeningIndexTool <output.json>\n".utf8))
    exit(1)
}

do {
    let book = try OpeningBook.load(tsvFiles: OpeningBook.bundledTSVFiles())
    try book.indexData().write(to: URL(fileURLWithPath: arguments[1]))
    print("Wrote \(book.count) positions to \(arguments[1])")
} catch {
    FileHandle.standardError.write(Data("Failed to build the opening index: \(error)\n".utf8))
    exit(1)
}
