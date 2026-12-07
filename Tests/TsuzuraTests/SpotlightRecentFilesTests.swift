import Testing
@testable import Tsuzura
import TsuzuraCore

@Test(arguments: [
    (["public.folder", "public.directory", "public.item"], RecentFile.Kind.folder),
    (["com.apple.package", "public.folder", "public.directory", "public.item"], RecentFile.Kind.package),
    (["public.plain-text", "public.text", "public.data", "public.item"], RecentFile.Kind.file),
])
func spotlightClassifiesFoldersPackagesAndRegularFiles(identifiers: [String], expected: RecentFile.Kind) {
    #expect(spotlightRecentFileKind(for: identifiers) == expected)
}
