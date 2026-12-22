import Foundation

/// Shared rules for whether `brew upgrade` would compile something:
/// the formula's own bottle, the new version's dependency closure, and
/// brew's installed-dependents check. Auto-update's bottles-only plan and
/// the manual "Upgrade without building from source" filter use the same
/// walk so they cannot disagree about a transitive source build.
public enum UpgradeCompileGraph {
    /// Names `brew upgrade <p>` may install or upgrade: the installed
    /// receipt plus, when known, the new formula version's declared
    /// dependencies. The receipt alone misses a dependency the new
    /// version added.
    public static func rootNames(_ p: Package) -> [String] {
        var names = p.dependencies ?? []
        if let current = p.currentDependencies { names.append(contentsOf: current) }
        return names
    }

    /// Direct names to follow from one package in the upgrade closure.
    /// An outdated formula uses its new version's declared dependencies;
    /// every formula also follows its receipt, which is already recursive
    /// in a real report and is the only list older reports have.
    public static func childNames(_ p: Package) -> [String] {
        var names = p.dependencies ?? []
        if let current = p.currentDependencies { names.append(contentsOf: current) }
        return names
    }

    /// The new version's dependency closure: every installed (or looked-up)
    /// formula reachable from `p`'s receipt and current declared deps, each
    /// followed through its own receipt and, when it would be upgraded, its
    /// own new declared deps. Unresolved names are those brew would have to
    /// install and that this inventory has no package for.
    ///
    /// A name listed on both the receipt and the new version is expanded
    /// once, on the first visit of that formula. That visit always walks
    /// the formula's own receipt, including when the formula is already up
    /// to date: a current mid-graph dependency can hide an outdated child
    /// that would compile. Older reports with a null `runtime_dependencies`
    /// fall back to declared names, which are not recursive, so the parent
    /// receipt cannot be trusted to already list the grandchild. Cycles
    /// stop at a package ID that was already expanded.
    public static func dependencyClosure(_ p: Package, graph: DependencyGraph) -> (packages: [Package], unresolved: [String]) {
        var seenIDs: Set<String> = [p.id]
        var unresolvedNames = Set<String>()
        var currentNames = Set(p.currentDependencies ?? [])
        var queue = rootNames(p)
        var out: [Package] = []
        var unresolved: [String] = []
        while !queue.isEmpty {
            let name = queue.removeFirst()
            guard let d = graph.formula(named: name) else {
                // A receipt name that is not installed was already ignored.
                // A name the new formula version declares must be resolved:
                // brew would install it, bottle or not.
                if currentNames.contains(name), unresolvedNames.insert(name).inserted {
                    unresolved.append(name)
                }
                continue
            }
            // Seeing the same formula again (receipt name, declared name,
            // or a cycle) must not skip the first visit's expansion, and
            // must not walk it a second time.
            guard seenIDs.insert(d.id).inserted else { continue }
            out.append(d)
            if let current = d.currentDependencies { currentNames.formUnion(current) }
            queue.append(contentsOf: childNames(d))
        }
        return (out, unresolved)
    }

    /// Whether bringing `d` in for this upgrade would compile: an outdated
    /// install with no bottle, or a formula that is not installed yet and
    /// has no bottle for this Mac. A current install is left alone even
    /// when it was not poured from a bottle.
    public static func dependencyNeedsSourceBuild(_ d: Package, compiles: (Package) -> Bool) -> Bool {
        if d.upgradeAvailable { return compiles(d) }
        guard d.kind == .formula, d.installedVersion.isEmpty, d.installedVersions.isEmpty else { return false }
        if d.prebuiltDownload == true { return false }
        return d.currentHasBottle != true && d.upgradeHasBottle != true
    }

    /// Installed-or-looked-up formulae the closure still cannot name.
    public static func missingDependencyNames(_ packages: [Package]) -> [String] {
        let graph = DependencyGraph(packages)
        var seen = Set<String>()
        var missing: [String] = []
        for p in packages where p.kind == .formula && p.upgradeAvailable {
            for name in dependencyClosure(p, graph: graph).unresolved where seen.insert(name).inserted {
                missing.append(name)
            }
        }
        return missing
    }

    /// The first formula in `p`'s upgrade dependency closure that would
    /// compile, or an unresolved new dependency name (fail closed: it may
    /// have no bottle). nil when every dependency can pour or is already
    /// installed at a satisfied version.
    public static func compilingDependency(of p: Package, graph: DependencyGraph,
                                           compiles: (Package) -> Bool) -> String? {
        let resolved = dependencyClosure(p, graph: graph)
        if let name = resolved.unresolved.first { return name }
        return resolved.packages.first { $0.kind == .formula && dependencyNeedsSourceBuild($0, compiles: compiles) }?.name
    }

    /// Formulae `brew upgrade` may also upgrade from `x`: its receipt
    /// dependencies, the new version's declared dependencies when `x` is
    /// outdated, and installed dependents. Pinned and current packages
    /// are left out: brew does not upgrade them.
    public static func chainNeighbors(_ x: Package, graph: DependencyGraph) -> [Package] {
        var out: [Package] = []
        var seen = Set<String>()
        func add(_ p: Package) {
            guard p.kind == .formula, seen.insert(p.id).inserted else { return }
            out.append(p)
        }
        for d in graph.dependencies(of: x) { add(d) }
        if x.upgradeAvailable {
            for name in x.currentDependencies ?? [] {
                if let d = graph.formula(named: name) { add(d) }
            }
        }
        for d in graph.dependents(of: x) { add(d) }
        return out.filter { $0.upgradeAvailable && !$0.pinned }
    }

    /// After an upgrade, brew's installed-dependents check upgrades the
    /// outdated dependents of what it upgraded (and their dependencies,
    /// and so on; pinned ones are left alone). The first one in that chain
    /// that would compile, or nil.
    public static func dependentThatCompiles(_ p: Package, graph: DependencyGraph,
                                             compiles: (Package) -> Bool) -> Package? {
        var seen: Set<String> = [p.id]
        var queue = [p]
        while !queue.isEmpty {
            let x = queue.removeFirst()
            for y in chainNeighbors(x, graph: graph) where seen.insert(y.id).inserted {
                if compiles(y) { return y }
                queue.append(y)
            }
        }
        return nil
    }
}
