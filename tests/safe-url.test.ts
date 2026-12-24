import { describe, expect, it } from "vitest";
import { safeHttpUrl, safeInternalPath } from "@/lib/utils";

describe("safeHttpUrl", () => {
  it("accepts web links only", () => {
    expect(safeHttpUrl("https://store.steampowered.com/app/730/")).toBe("https://store.steampowered.com/app/730/");
    for (const value of ["javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,x", "steam://run/730", "nope", null, 5]) {
      expect(safeHttpUrl(value)).toBeNull();
    }
  });
});

describe("safeInternalPath", () => {
  const origin = "https://listed.test";
  it("keeps paths on this site", () => {
    expect(safeInternalPath("/s/ABC234?tab=1#top", origin)).toBe("/s/ABC234?tab=1#top");
    expect(safeInternalPath(null, origin)).toBe("/");
  });
  it.each(["//evil.test", "/\\evil.test", "/\t/evil.test", "/\n/evil.test", "https://evil.test", "evil"])("refuses %j", (value) => {
    expect(safeInternalPath(value, origin)).toBe("/");
  });
});
