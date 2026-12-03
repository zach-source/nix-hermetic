import assert from "node:assert/strict";
import { test } from "node:test";
import { add } from "./math.mjs";

test("add", () => {
  assert.equal(add(2, 3), 5);
});
