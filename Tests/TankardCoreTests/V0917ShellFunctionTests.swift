import Testing
@testable import TankardCore

/// tank-astra-94: an assignment inside a shell function the profile never
/// calls isn't in effect, so Tankard must not hand it to brew.
struct V0917ShellFunctionTests {
    private let proxy = "http://proxy.corp:8080"

    @Test(arguments: [
        "proxy_on() {\n  export https_proxy=http://proxy.corp:8080\n}\n",
        "proxy_on () {\n  export https_proxy=http://proxy.corp:8080\n}\n",
        "function proxy_on {\n  export https_proxy=http://proxy.corp:8080\n}\n",
        "function proxy_on() {\n  export https_proxy=http://proxy.corp:8080\n}\n",
        "proxy_on()\n{\n  export https_proxy=http://proxy.corp:8080\n}\n",
        "proxy-on() { # work only\n\texport https_proxy=http://proxy.corp:8080\n\techo ${https_proxy}\n}\n",
        "proxy_on() (\n  export https_proxy=http://proxy.corp:8080\n)\n",
        "  proxy_on() {\n    export https_proxy=http://proxy.corp:8080\n  }\n",
    ])
    func anUncalledFunctionsBodyIsNotRead(function: String) {
        let vars = EnvFileParser.parseShell(function + "export HOMEBREW_AFTER=1\n")
        #expect(vars["https_proxy"] == nil)
        #expect(vars["HOMEBREW_AFTER"] == "1")
    }

    @Test func aNestedBlockDoesNotEndTheBody() {
        let text = """
        proxy_on() {
          if true; then
            { echo on
            }
          fi
          export https_proxy=http://proxy.corp:8080
        }
        export HOMEBREW_AFTER=1
        """
        let vars = EnvFileParser.parseShell(text)
        #expect(vars["https_proxy"] == nil)
        #expect(vars["HOMEBREW_AFTER"] == "1")
    }

    /// GUARD: a function the profile calls itself does take effect.
    @Test func aFunctionTheProfileCallsIsStillRead() {
        let vars = EnvFileParser.parseShell("proxy_on() {\n  export https_proxy=\(proxy)\n}\nproxy_on\n")
        #expect(vars["https_proxy"] == proxy)
    }

    /// GUARD: one-line functions end where they start, and nothing after
    /// them is lost.
    @Test(arguments: [
        "ll() { ls -l; }\n", "function ll { ls -l; } # list\n", "ll()\n{ ls -l; }\n", "alias ll='ls -l'\n",
    ])
    func linesAfterAOneLineFunctionAreRead(line: String) {
        #expect(EnvFileParser.parseShell(line + "export https_proxy=\(proxy)\n")["https_proxy"] == proxy)
    }

    /// GUARD: a brace that never closes must not swallow the rest of the file.
    @Test func anUnclosedFunctionHidesNothing() {
        #expect(EnvFileParser.parseShell("odd() {\nexport https_proxy=\(proxy)\n")["https_proxy"] == proxy)
    }
}
