import Foundation
import Testing
@testable import EditorCore

struct ProjectPlanTests {
    @Test func parsesAPlanReplyWithEmphasisAndOpenQuestions() throws {
        let reply = """
        **Goal:** Ship chat persistence so chats survive a relaunch.

        **Steps:**
        1. Save chats to disk — Done when: a reopened window lists past chats
        2) Restore composer drafts
           Done when: the message field keeps its text
        3. Show saved plan (Done when: the Plan entry shows the next step)

        **Blockers:**
        - Codex adapter waits on step 19

        Should drafts include attachments?
        """
        let plan = try #require(ProjectPlan.parse(reply))
        #expect(plan.goal == "Ship chat persistence so chats survive a relaunch.")
        #expect(plan.steps.map(\.title) == ["Save chats to disk", "Restore composer drafts", "Show saved plan"])
        #expect(plan.steps.map(\.doneWhen) == ["a reopened window lists past chats", "the message field keeps its text",
                                               "the Plan entry shows the next step"])
        #expect(plan.blockers == ["Codex adapter waits on step 19"])
        #expect(plan.nextStepIndex == 0)
    }

    @Test func parsesAFencedReplyWithBlockersUnderEachStep() throws {
        // Recorded from the on-device model with the Plan profile.
        let reply = """
        ```markdown
        # Plan a small notes app

        **Goal**: Create a simple notes application with the ability to edit notes and search across them.

        **Steps**:
        1. **Create a list of notes** — Done when: All notes are stored in a structured format.
           - Blockers: None

        2. **Edit a note** — Done when: A note can be opened, modified, and saved.
           - Blockers: Needs the list from step 1

        3. **Implement search functionality** — Done when: ⌘F opens a search bar that filters across notes.
           - Blockers: None
        ```
        """
        let plan = try #require(ProjectPlan.parse(reply))
        #expect(plan.goal == "Create a simple notes application with the ability to edit notes and search across them.")
        #expect(plan.steps.map(\.title) == ["Create a list of notes", "Edit a note", "Implement search functionality"])
        #expect(plan.steps[2].doneWhen == "⌘F opens a search bar that filters across notes.")
        #expect(plan.blockers == ["Edit a note: Needs the list from step 1"])
    }

    @Test func replyWithoutGoalOrStepsIsNotAPlan() {
        #expect(ProjectPlan.parse("Here is how tasks work: open Settings.") == nil)
        #expect(ProjectPlan.parse("Goal: Something\nBlockers:\n- None") == nil)
    }

    @Test func markdownRoundTripsStatusAndNoneBlockers() throws {
        var plan = ProjectPlan(goal: "G", steps: [.init(title: "A", doneWhen: "a works"), .init(title: "B"),
                                                  .init(title: "C", doneWhen: "c")])
        plan.steps[0].status = .done
        plan.steps[1].status = .started
        #expect(plan.markdown == """
            Goal: G

            Steps:
            1. [x] A — Done when: a works
            2. [~] B
            3. [ ] C — Done when: c

            Blockers:
            - None

            """)
        let read = try #require(ProjectPlan.parse(plan.markdown))
        #expect(read == plan)
        #expect(read.nextStepIndex == 1)
    }

    @Test func savesUnderDotPreAndLoadsBack() throws {
        let main = FileManager.default.temporaryDirectory.appending(path: "plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: main) }
        #expect(ProjectPlan.load(main: main) == nil)
        let plan = ProjectPlan(goal: "G", steps: [.init(title: "A", doneWhen: "a")], blockers: ["waiting on review"])
        try plan.save(main: main)
        #expect(FileManager.default.fileExists(atPath: main.appending(path: ".pre/plan.md").path))
        #expect(FileManager.default.fileExists(atPath: main.appending(path: ".pre/.gitignore").path))
        #expect(ProjectPlan.load(main: main) == plan)
    }

    @Test func delegationPromptCarriesTheIntendedOutcome() {
        let plan = ProjectPlan(goal: "Ship it", steps: [.init(title: "A"), .init(title: "Restore drafts", doneWhen: "text survives.")],
                               blockers: ["CI is red"])
        #expect(plan.delegationPrompt(for: 1) == """
            Work on step 2 of our plan: Restore drafts.
            Intended outcome — done when: text survives.
            Goal: Ship it
            Known blockers: CI is red
            """)
    }
}
