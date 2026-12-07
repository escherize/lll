/// <reference path="../pb_data/types.d.ts" />

// LLL-547: project-level grants. members.projects names projects a member
// reads without reading their team. Owner decisions (2026-12-06):
//
//  - A project grant admits the project's issues and everything hanging off
//    them: comments, claims, asks, evidence, favorites, audit rows, and the
//    issue's attachments (file access follows the issue's view rule). It
//    writes them exactly as a team grant would: mode "rw" or an Editor role
//    on the issue's team.
//  - Of the rest of the team the grantee reads the team record and the
//    team's labels, and of its projects only the granted one. Never docs,
//    webhooks, other projects or their issues. Team-level writes (labels,
//    projects, docs, webhooks, the team itself) keep their team-only rules.
//  - Moving an issue to another project needs the caller (and its owner) to
//    read the destination, mirroring the team-move rule
//    (1793917975_scoped_team_moves.js). The destination is resolved through
//    its own @collection alias, so it does not reuse the source's join.
//  - The roster (LLL-551) adds members who read a project the caller reads.
//
// No member may set projects through the records API; a superuser does.
// The relation starts empty, so no existing grant changes.
const rules = require(`${__migrations}/lib/rules.js`);

const SEES = (field) => `(@request.auth.scope = "all" || @request.auth.teams.id ?= ${field})`;
const OWNER_SEES = (field) => `(@request.auth.owner = "" || @request.auth.owner.scope = "all" || @request.auth.owner.teams.id ?= ${field})`;
const or = (clause, extra) => clause.slice(0, -1) + ` || ${extra})`;

// PocketBase compares a missing value as "": `@request.auth.projects.id ?=
// project` holds for a member with no grants on an issue with no project.
// Every term therefore names a non-empty value on the record's side.
// collection -> [team field, the project-grant term for the caller, for its owner, rules]
const ALL_RULES = ["listRule", "viewRule", "createRule", "updateRule", "deleteRule"];
const READS = ["listRule", "viewRule"];
const grant = (who, value) => `(${value} != "" && ${who}.projects.id ?= ${value})`;
const teamGrant = (who, value) => `(${value} != "" && ${who}.projects.team ?= ${value})`;
const ISSUE_ROWS = {
  issues: ["team", grant("@request.auth", "project"), grant("@request.auth.owner", "project"), ALL_RULES],
  comments: ["issue.team", grant("@request.auth", "issue.project"), grant("@request.auth.owner", "issue.project"), ALL_RULES],
  favorites: ["issue.team", grant("@request.auth", "issue.project"), grant("@request.auth.owner", "issue.project"), ALL_RULES],
  claims: ["issue.team", grant("@request.auth", "issue.project"), grant("@request.auth.owner", "issue.project"), READS],
  asks: ["issue.team", grant("@request.auth", "issue.project"), grant("@request.auth.owner", "issue.project"), READS],
  evidence: ["issue.team", grant("@request.auth", "issue.project"), grant("@request.auth.owner", "issue.project"), READS],
  audit_events: ["team", grant("@request.auth", "project"), grant("@request.auth.owner", "project"), READS],
  // Team-level records: read only.
  labels: ["team", teamGrant("@request.auth", "team"), teamGrant("@request.auth.owner", "team"), READS],
  projects: ["team", grant("@request.auth", "id"), grant("@request.auth.owner", "id"), READS],
};

const DEST = "@collection.members:lll_project_destination";
const PROJECT_DESTINATION = `${DEST}.id ?= @request.auth.id && (@request.body.project:isset = false || (` +
  `(@request.auth.scope = "all" || ${DEST}.teams.id ?= team || ${grant(DEST, "@request.body.project")}) && ` +
  `(@request.auth.owner = "" || @request.auth.owner.scope = "all" || ${DEST}.owner.teams.id ?= team || ` +
  `${grant(`${DEST}.owner`, "@request.body.project")})))`;

const ADMIN = '(@request.auth.workspace_role = "admin" && @request.auth.kind = "person" && @request.auth.owner = "")';
const TEAM_SEES = `((@request.auth.scope = "all" || @request.auth.teams.id ?= id) || ${ADMIN})`;
const TEAM_OWNER_SEES = `((@request.auth.owner = "" || @request.auth.owner.scope = "all" || @request.auth.owner.teams.id ?= id) || ${ADMIN})`;
const TEAM_SEES_NEW = `((@request.auth.scope = "all" || @request.auth.teams.id ?= id || ${teamGrant("@request.auth", "id")}) || ${ADMIN})`;
const TEAM_OWNER_SEES_NEW = `((@request.auth.owner = "" || @request.auth.owner.scope = "all" || @request.auth.owner.teams.id ?= id || ${teamGrant("@request.auth.owner", "id")}) || ${ADMIN})`;

const ROSTER_TEAMS = '((@request.auth.scope = "all" || teams.id ?= @request.auth.teams.id) && (@request.auth.owner = "" || @request.auth.owner.scope = "all" || teams.id ?= @request.auth.owner.teams.id))';
const ROSTER_OLD = '((@request.auth.scope = "all" && (@request.auth.owner = "" || @request.auth.owner.scope = "all")) || id = @request.auth.id || owner = @request.auth.id || (scope = "all" && kind != "bot") || ' + ROSTER_TEAMS + ')';
// A member reading a project the caller reads through its project grant,
// and a project grantee of a project in a team the caller reads; each held
// within the caller's owner the same way.
// Both sides of these are relations, either of which may be empty: each
// names a non-empty length first.
const ROSTER_MINE = '(@request.auth.projects:length > 0 && (teams.id ?= @request.auth.projects.team || projects.id ?= @request.auth.projects.id) && ' +
  '(@request.auth.owner = "" || @request.auth.owner.scope = "all" || teams.id ?= @request.auth.owner.teams.id || ' +
  '(@request.auth.owner.projects:length > 0 && (teams.id ?= @request.auth.owner.projects.team || projects.id ?= @request.auth.owner.projects.id))))';
const ROSTER_THEIRS = '(projects:length > 0 && @request.auth.teams:length > 0 && projects.team ?= @request.auth.teams.id && ' +
  '(@request.auth.owner = "" || @request.auth.owner.scope = "all" || projects.team ?= @request.auth.owner.teams.id))';
const ROSTER_NEW = ROSTER_OLD.slice(0, -1) + ` || ${ROSTER_MINE} || ${ROSTER_THEIRS})`;
const NO_PROJECTS = "@request.body.projects:isset = false";

function swap(app, name, rule, before, after) {
  rules.removeClause(app, name, rule, before);
  rules.addClause(app, name, rule, after);
}

function change(app, forward) {
  for (const [name, [team, mine, owners, which]] of Object.entries(ISSUE_ROWS)) {
    const pairs = [[SEES(team), or(SEES(team), mine)], [OWNER_SEES(team), or(OWNER_SEES(team), owners)]];
    for (const rule of which) {
      for (const [before, after] of pairs) {
        if (forward) swap(app, name, rule, before, after);
        else swap(app, name, rule, after, before);
      }
    }
  }
  for (const rule of READS) {
    if (forward) {
      swap(app, "teams", rule, TEAM_SEES, TEAM_SEES_NEW);
      swap(app, "teams", rule, TEAM_OWNER_SEES, TEAM_OWNER_SEES_NEW);
      swap(app, "members", rule, ROSTER_OLD, ROSTER_NEW);
    } else {
      swap(app, "teams", rule, TEAM_SEES_NEW, TEAM_SEES);
      swap(app, "teams", rule, TEAM_OWNER_SEES_NEW, TEAM_OWNER_SEES);
      swap(app, "members", rule, ROSTER_NEW, ROSTER_OLD);
    }
  }
  if (forward) {
    rules.addClause(app, "issues", "updateRule", PROJECT_DESTINATION);
    rules.addClause(app, "members", "createRule", NO_PROJECTS);
    rules.addClause(app, "members", "updateRule", NO_PROJECTS);
  } else {
    rules.removeClause(app, "issues", "updateRule", PROJECT_DESTINATION);
    rules.removeClause(app, "members", "createRule", NO_PROJECTS);
    rules.removeClause(app, "members", "updateRule", NO_PROJECTS);
  }
}

migrate((app) => {
  const members = app.findCollectionByNameOrId("members");
  const projects = app.findCollectionByNameOrId("projects");
  members.fields.add(new RelationField({ name: "projects", collectionId: projects.id, maxSelect: 999, cascadeDelete: false }));
  app.save(members);
  change(app, true);
}, (app) => {
  // A downgrade must not silently turn a project grant into nothing, or
  // leave a grantee with an unexplained loss: refuse while one exists.
  const granted = app.findRecordsByFilter("members", "projects:length > 0", "", 1, 0);
  if (granted.length) throw new Error("Cannot downgrade while a member holds a project grant; remove the grants first or roll forward");
  change(app, false);
  const members = app.findCollectionByNameOrId("members");
  members.fields.removeByName("projects");
  app.save(members);
});
