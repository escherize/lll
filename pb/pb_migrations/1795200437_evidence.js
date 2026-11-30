/// <reference path="../pb_data/types.d.ts" />

// Evidence (LLL-437). One record is one command that was run for an issue:
// the command, its exit code, optionally one file it produced (a log, a
// screenshot), who recorded it (member and session label) and when. A
// nonzero exit code is evidence too; nothing here judges it.
//
// Every write goes through gopb (evidence.go): the member is the
// authenticated one, and a record never changes after it is written. So
// create, update and delete are null (superuser only), as on asks, and gopb
// refuses a create or an update from a superuser as well. Each write appends an
// audit_events row, so this migration also admits "evidence" as an audited
// collection. Reads follow the issue's team, with the asks read rule.
const READ = '@request.auth.id != "" && (@request.auth.scope = "all" || @request.auth.teams.id ?= issue.team) && ' +
  '(@request.auth.owner = "" || @request.auth.owner.scope = "all" || @request.auth.owner.teams.id ?= issue.team)';

// The agent label's shape, as on claims, comments and asks.
const AGENT_LABEL = "^[A-Za-z0-9._-]*$";

migrate((app) => {
  const issues = app.findCollectionByNameOrId("issues");
  const members = app.findCollectionByNameOrId("members");
  const evidence = new Collection({
    type: "base",
    name: "evidence",
    listRule: READ,
    viewRule: READ,
    createRule: null,
    updateRule: null,
    deleteRule: null,
    fields: [
      // Evidence does not outlive its issue.
      { name: "issue", type: "relation", required: true, collectionId: issues.id, maxSelect: 1, cascadeDelete: true },
      { name: "command", type: "text", required: true, max: 4000 },
      // Not `required`: PocketBase reads a required number as nonzero, and 0
      // is the exit code that matters most. The route requires it be sent.
      { name: "exit_code", type: "number", onlyInt: true },
      // Stored as issue attachments are: protected, read with a file token.
      { name: "artifact", type: "file", maxSelect: 1, maxSize: 20 * 1024 * 1024, protected: true },
      // Empty for a superuser, whose token names no member.
      { name: "member", type: "relation", collectionId: members.id, maxSelect: 1, cascadeDelete: false },
      // The member's name as stored when the evidence was recorded, so it
      // still says who after that member is deleted and `member` is cleared.
      { name: "member_name", type: "text", max: 200 },
      { name: "agent", type: "text", max: 64, pattern: AGENT_LABEL },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
    ],
    indexes: ["CREATE INDEX idx_evidence_issue ON evidence (issue, created)"],
  });
  app.save(evidence);
  // Evidence writes are audited like ask writes (gopb audit.go).
  const events = app.findCollectionByNameOrId("audit_events");
  events.fields.getByName("collection").values = ["issues", "comments", "claims", "asks", "evidence"];
  app.save(events);
}, (app) => {
  // Rows already written about evidence stay: the log outlives what it describes.
  const events = app.findCollectionByNameOrId("audit_events");
  events.fields.getByName("collection").values = ["issues", "comments", "claims", "asks"];
  app.save(events);
  app.delete(app.findCollectionByNameOrId("evidence"));
});
