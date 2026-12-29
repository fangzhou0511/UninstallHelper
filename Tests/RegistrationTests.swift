import Foundation

// All reports are synthetic. Never start a subprocess or request authorization.
@main struct RegistrationTests {
    static func main() {
        let report = """
        Records for UID 77 : Other
        Bundle Identifier: org.test.Other
        Records for UID 777 : Active
          Bundle Identifier: org.test.Writer
          Bundle Identifier: org.test.Reader
          Bundle Identifier: org.test.Writer
          Path: /Applications/Writer.app
          Bundle Identifier: /not/a/bundle
          Bundle Identifier:
        Records for UID 7771 : Another
          Bundle Identifier: org.test.Helper
        """
        var invocations = 0
        var cache = RegistrationCache.unchecked
        func check(refresh: Bool, status: Int32 = 0) {
            guard cache.begin(refresh: refresh) else { return }
            precondition(cache.status(for: "org.test.Writer") == .reading)
            precondition(!cache.begin(refresh: false) && !cache.begin(refresh: true))
            cache = .read(uid: 777) {
                invocations += 1
                return (status, report)
            }
        }
        precondition(cache.status(for: "org.test.Writer") == .unchecked && invocations == 0)
        check(refresh: false)
        precondition(cache == .loaded(["org.test.Writer", "org.test.Reader"]))
        precondition(cache.status(for: "org.test.Writer") == .found)
        precondition(cache.status(for: "org.test.Reader") == .found)
        precondition(cache.status(for: "org.test.Writer.Helper") == .absent)
        precondition(cache.status(for: "org.test.Other") == .absent)
        precondition(cache.status(for: "org.test.Helper") == .absent)
        precondition(cache.status(for: nil) == .unchecked)
        check(refresh: false)
        precondition(invocations == 1)
        print("PASS one explicit report serves multiple apps without retaining paths or another account")
        check(refresh: true, status: 1)
        precondition(cache.status(for: "org.test.Writer") == .unavailable)
        check(refresh: false)
        precondition(invocations == 2)
        check(refresh: true)
        precondition(invocations == 3 && cache.status(for: "org.test.Writer") == .found)
        let rejected = RegistrationCache.read(uid: 777) { throw Problem("cancelled") }
        precondition(rejected == .unavailable)
        print("PASS no concurrent reads, implicit refresh or automatic retry after cancellation")
        precondition(RegistrationCache.parse(report, uid: 1) == .unavailable)
        precondition(RegistrationCache.parse("Records for UID 777 :\n", uid: 777) == .loaded([]))
        precondition(RegistrationCache.parse("", uid: 777) == .unavailable)
        let malformed = "Records for UID 777:\r\nRecords for UID unknown\r\nBundle Identifier: org.test.Other"
        precondition(RegistrationCache.parse(malformed, uid: 777) == .loaded([]))
        precondition(Registration.parse(report, uid: 777, identifier: "org.test.Writer") == .found)
        print("PASS missing or malformed account sections cannot leak other accounts' results")
    }
}
