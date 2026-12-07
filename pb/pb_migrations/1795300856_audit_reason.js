/// <reference path="../pb_data/types.d.ts" />

// The reason on an audit row (LLL-856, owner decision 2026-12-06). A write
// forced over a guard carries the forcer's --reason; deleting an issue over
// an open ask requires one. A comment cannot keep it, because the comment is
// deleted with the issue, so the audit row does: gopb (audit.go) copies the
// request's reason onto every row the write appends. Empty when the write
// gave none. gopb caps it at 2000 characters, the field's own limit, so a
// long reason is cut rather than failing the write it describes.
migrate((app) => {
  const events = app.findCollectionByNameOrId("audit_events");
  events.fields.add(new TextField({ name: "reason", max: 2000 }));
  app.save(events);
}, (app) => {
  const events = app.findCollectionByNameOrId("audit_events");
  events.fields.removeByName("reason");
  app.save(events);
});
