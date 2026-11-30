/// <reference path="../pb_data/types.d.ts" />

// Asks (LLL-837, owner decision 2026-11-29). An ask is a question on an
// issue that a person has to answer: the question, who asked (member and
// session label), when, and optionally who it is for. An issue "needs a
// human" exactly when it has an ask with status "open"; nothing stores that
// flag.
//
//   open        waiting for an answer
//   answered    `answer`, `answered_by`, `answered_agent` and `closed` are set
//   unanswered  the issue was forced to done or cancelled over it; `closed`
//               is set and `answer` is empty
//
// Every write goes through gopb (asks.go): the asker is the authenticated
// member, and answering is one transaction that checks the ask is still
// open and that the answerer is not the session that asked. Each write
// appends an audit_events row, so this migration also admits "asks" as an
// audited collection. So create, update and delete are null (superuser only), as on
// claims. Reads follow the issue's team, with the claims read rule.
const READ = '@request.auth.id != "" && (@request.auth.scope = "all" || @request.auth.teams.id ?= issue.team) && ' +
  '(@request.auth.owner = "" || @request.auth.owner.scope = "all" || @request.auth.owner.teams.id ?= issue.team)';

// The agent label's shape, as on claims and comments (1791300000_agent_labels.js).
const AGENT_LABEL = "^[A-Za-z0-9._-]*$";

migrate((app) => {
  const issues = app.findCollectionByNameOrId("issues");
  const members = app.findCollectionByNameOrId("members");
  const member = (name) => ({ name, type: "relation", collectionId: members.id, maxSelect: 1, cascadeDelete: false });
  const asks = new Collection({
    type: "base",
    name: "asks",
    listRule: READ,
    viewRule: READ,
    createRule: null,
    updateRule: null,
    deleteRule: null,
    fields: [
      // An ask does not outlive its issue.
      { name: "issue", type: "relation", required: true, collectionId: issues.id, maxSelect: 1, cascadeDelete: true },
      { name: "question", type: "text", required: true, max: 20000 },
      // Empty for a superuser, whose token names no member.
      member("asker"),
      // The asker's name as stored when the ask was opened, so the ask still
      // says who asked after that member is deleted and `asker` is cleared.
      { name: "asker_name", type: "text", max: 200 },
      { name: "agent", type: "text", max: 64, pattern: AGENT_LABEL },
      member("for_member"),
      { name: "status", type: "select", required: true, maxSelect: 1, values: ["open", "answered", "unanswered"] },
      { name: "answer", type: "text", max: 20000 },
      member("answered_by"),
      { name: "answered_by_name", type: "text", max: 200 },
      { name: "answered_agent", type: "text", max: 64, pattern: AGENT_LABEL },
      { name: "closed", type: "date" },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
    ],
    indexes: ["CREATE INDEX idx_asks_issue_status ON asks (issue, status)"],
  });
  app.save(asks);
  // Ask writes are audited like claim writes (gopb audit.go).
  const events = app.findCollectionByNameOrId("audit_events");
  events.fields.getByName("collection").values = ["issues", "comments", "claims", "asks"];
  app.save(events);
}, (app) => {
  // Rows already written about asks stay: the log outlives what it describes.
  const events = app.findCollectionByNameOrId("audit_events");
  events.fields.getByName("collection").values = ["issues", "comments", "claims"];
  app.save(events);
  app.delete(app.findCollectionByNameOrId("asks"));
});
