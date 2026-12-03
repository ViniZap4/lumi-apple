import Foundation

/// The demo project the web's mock (`MOCK_PM=1`) serves, as whole files:
/// "Lumi App" (key APP) with two older closed sprints, a closed and a
/// current sprint, three milestones, two epics and ten issues, dated
/// relative to `today`. Tests and offscreen renders plan over it.
public enum ProjectDemoBook {
    static func yaml(_ fm: [(String, Any)]) -> String {
        var y = "---\n"
        for (k, v) in fm {
            if let xs = v as? [String] {
                y += "\(k):\n" + xs.map { "  - \($0)\n" }.joined()
            } else if let n = v as? Int {
                y += "\(k): \(n)\n"
            } else if let s = v as? String {
                let needsQuote = s.contains(":") || s.hasPrefix("[") || s.hasPrefix("#") || s.hasPrefix("@") || Double(s) != nil
                y += "\(k): " + (needsQuote ? "\"\(s)\"" : s) + "\n"
            }
        }
        return y + "---\n"
    }

    public static func files(today: String) -> [String: String] {
        func d(_ n: Int) -> String { PMDate.add(today, n) }
        let p = "Projetos/Lumi App"
        var out: [String: String] = [:]
        func add(_ path: String, _ body: String, _ fm: [(String, Any)]) { out[path] = yaml(fm) + "\n" + body }
        add("\(p)/project.md", "# Lumi App\n\nO aplicativo de notas em markdown, com sincronização ao vivo.\n",
            [("lumi", "project"), ("key", "APP"), ("title", "Lumi App"), ("status", "active"), ("owner", "ana"), ("cadence", "2w"),
             ("start", d(-28)), ("target", d(45))])
        add("\(p)/backlog.md", [
            "## Ideias", "", "- [ ] [APP-9 Exportar PDF](<notas/APP-9 Exportar PDF.md>) ^b9",
            "- [ ] [APP-10 Atalhos globais](<notas/APP-10 Atalhos globais.md>) ^b10", "- [ ] Tema de alto contraste [est:: 2]", "",
            "## Pronto", "", "- [ ] [APP-7 Busca por tags](<notas/APP-7 Busca por tags.md>) ^b7", "- [ ] [APP-8 Lixeira](<notas/APP-8 Lixeira.md>) ^b8", "",
            "## Refinar", "", "- [?] Sincronizar anexos grandes [est:: 8]", "",
        ].joined(separator: "\n"), [("kanban-plugin", "board")])
        add("\(p)/sprints/S-1.md", ["## A fazer", "", "", "## Feito", "", "**Complete**", "- [x] Escolher a stack [est:: 2] ✅ \(d(-45))",
                                    "- [x] Repositório e CI [est:: 3] ✅ \(d(-44))", ""].joined(separator: "\n"),
            [("lumi", "sprint"), ("kanban-plugin", "board"), ("start", d(-56)), ("end", d(-43)), ("status", "closed"), ("goal", "Fundação"), ("capacity", 8)])
        add("\(p)/sprints/S0.md", ["## A fazer", "", "", "## Feito", "", "**Complete**", "- [x] Protótipo do editor [est:: 5] ✅ \(d(-31))",
                                   "- [x] Pesquisa com usuários [est:: 3] ✅ \(d(-30))", "- [x] Design do app [est:: 4] ✅ \(d(-29))", ""].joined(separator: "\n"),
            [("lumi", "sprint"), ("kanban-plugin", "board"), ("start", d(-42)), ("end", d(-29)), ("status", "closed"), ("goal", "Protótipo"), ("capacity", 12)])
        add("\(p)/sprints/S1.md", ["## A fazer", "", "", "## Fazendo", "", "", "## Feito", "", "**Complete**",
                                   "- [x] [APP-1 Login](<../notas/APP-1 Login.md>) ^s1 ✅ \(d(-17))",
                                   "- [x] [APP-2 Logout](<../notas/APP-2 Logout.md>) ^s2 ✅ \(d(-16))",
                                   "- [x] Ajustes de layout [est:: 2] ✅ \(d(-15))", ""].joined(separator: "\n"),
            [("lumi", "sprint"), ("kanban-plugin", "board"), ("start", d(-28)), ("end", d(-15)), ("status", "closed"), ("goal", "Autenticação"), ("capacity", 10)])
        add("\(p)/sprints/S2.md", ["## A fazer", "", "- [ ] [APP-5 Notificações](<../notas/APP-5 Notificações.md>) ^s5",
                                   "- [!] Corrigir crash no iPad [est:: 2] ➕ \(d(-3))", "", "## Fazendo", "",
                                   "- [/] [APP-3 Perfil](<../notas/APP-3 Perfil.md>) ^s3", "- [/!] [APP-6 Modo offline](<../notas/APP-6 Modo offline.md>) ^s6", "",
                                   "## Revisão", "", "- [ ] [APP-4 Avatar](<../notas/APP-4 Avatar.md>) ^s4", "", "## Feito", "", "**Complete**",
                                   "- [x] Revisar textos [est:: 1] ✅ \(d(-6))", "- [-] Spike de push nativo [est:: 2] ❌ \(d(-4))", ""].joined(separator: "\n"),
            [("lumi", "sprint"), ("kanban-plugin", "board"), ("start", d(-14)), ("end", d(6)), ("status", "active"), ("goal", "Perfil e modo offline"), ("capacity", 18)])
        add("\(p)/milestones/Beta.md", "# Beta\n\nPrimeira versão pública para testadores.\n\n- [x] Escopo fechado\n- [ ] Lançar no TestFlight\n",
            [("lumi", "milestone"), ("title", "Beta"), ("status", "aberto"), ("due", d(10)), ("goal", "Testadores usando o app")])
        add("\(p)/milestones/1.0.md", "# 1.0\n\nLançamento nas lojas.\n", [("lumi", "milestone"), ("title", "1.0"), ("status", "aberto"), ("due", d(40))])
        add("\(p)/milestones/Alpha.md", "# Alpha\n", [("lumi", "milestone"), ("title", "Alpha"), ("status", "concluído"), ("due", d(-20))])
        add("\(p)/epicos/Autenticação.md", "# Autenticação\n",
            [("lumi", "epic"), ("title", "Autenticação"), ("status", "aberto"), ("milestone", "[Beta](../milestones/Beta.md)"), ("owner", "ana"),
             ("color", "4"), ("start", d(-28)), ("target", d(5))])
        add("\(p)/epicos/Offline.md", "# Offline\n",
            [("lumi", "epic"), ("title", "Offline"), ("status", "aberto"), ("milestone", "[1.0](../milestones/1.0.md)"), ("owner", "bruno"),
             ("color", "5"), ("start", d(-10)), ("target", d(30))])
        func issue(_ n: Int, _ title: String, _ fm: [(String, Any)]) {
            add("\(p)/notas/APP-\(n) \(title).md", "# \(title)\n\n## Critérios\n\n- [ ] Pronto para revisão\n", [("lumi", "issue"), ("title", title)] + fm)
        }
        let auth = "[Autenticação](../epicos/Autenticação.md)", off = "[Offline](../epicos/Offline.md)"
        issue(1, "Login", [("status", "Feito"), ("est", 3), ("assignee", "ana"), ("epic", auth), ("priority", "p1"), ("labels", ["auth"])])
        issue(2, "Logout", [("status", "Feito"), ("est", 2), ("assignee", "ana"), ("epic", auth), ("labels", ["auth"])])
        issue(3, "Perfil", [("status", "Fazendo"), ("est", 5), ("assignee", "bruno"), ("epic", auth), ("due", d(4)), ("priority", "p2")])
        issue(4, "Avatar", [("status", "Revisão"), ("est", 2), ("assignee", "carla"), ("epic", auth), ("labels", ["ui"])])
        issue(5, "Notificações", [("status", "A fazer"), ("est", 3), ("assignee", "bruno"), ("milestone", "[Beta](../milestones/Beta.md)"), ("due", d(6))])
        issue(6, "Modo offline", [("status", "Fazendo"), ("est", 8), ("assignee", "ana"), ("epic", off), ("priority", "p1"), ("labels", ["sync"])])
        issue(7, "Busca por tags", [("status", "Pronto"), ("est", 3), ("epic", off)])
        issue(8, "Lixeira", [("status", "Pronto"), ("est", 2), ("milestone", "[1.0](../milestones/1.0.md)")])
        issue(9, "Exportar PDF", [("status", "Ideias"), ("est", 5), ("labels", ["export"])])
        issue(10, "Atalhos globais", [("status", "Ideias")])
        add("Tabela de issues.md", "# Tabela de issues\n\nUma visão de tabela sobre a pasta de issues.\n",
            [("lumi-view", "table"), ("folder", "\(p)/notas"), ("columns", ["title", "status", "assignee", "est", "due"])])
        return out
    }
}
