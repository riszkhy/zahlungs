# Unggah foto produk — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin picks a photo for a product on the product form; it is shrunk in the browser, checked and stored on the server's disk, and its `/uploads/...` address goes into `products.image_url`.

**Architecture:** A storage module `Zahlungs.Catalog.Photos` (one door: detect type, store, delete, path) under a configured folder. `Catalog.create_product/3` and `update_product/4` take a `photo:` option and decide `image_url` (upload → address, remove → nil, typed link → link, else unchanged), writing the new file before the save, removing it if the save fails, and removing the old one after the save. The endpoint serves `/uploads` from the configured folder at runtime; the product form uses LiveView uploads fed by a resizing JS hook.

**Tech Stack:** Elixir 1.18, Phoenix 1.8, LiveView 1.2 (`allow_upload`, `live_file_input`, hook `upload/2`), canvas in the browser. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-12-foto-produk-design.md`

## Global Constraints

- Accepted: JPEG (`FF D8 FF`), PNG (`89 50 4E 47 0D 0A 1A 0A`), WebP (`RIFF` + 4 bytes + `WEBP`), judged by bytes only; stored extension `jpg` / `png` / `webp` from the detected type.
- Max 1 MB per file (`1_000_000` bytes), one file per product; browser resize: longest side ≤ 800 px, JPEG quality 0.85, never enlarged.
- File path `<uploads_dir>/products/<organization_id>/<32 hex chars>.<ext>`; address `/uploads/products/<organization_id>/<32 hex chars>.<ext>`.
- A typed link (`image_url` from params) must be blank or start with `http://` / `https://`; `/uploads/...` is only ever set by the server.
- Config `config :zahlungs, :uploads_dir`; prod from `UPLOADS_DIR` (runtime.exs); dev `uploads/` at the project root (gitignored, dockerignored); test a temp folder.
- `/uploads` is public, served before the session plugs, only `jpg jpeg png webp`, header `x-content-type-options: nosniff`, no listing.
- Copy (Indonesian): "Foto", "Pilih foto", "Hapus foto", "JPG, PNG atau WebP. Dikecilkan otomatis.", "atau pakai link gambar", error "Foto harus JPG, PNG atau WebP.", "Foto terlalu besar (maks. 1 MB).", "Link gambar harus diawali http:// atau https://".
- Code, comments, commits in English; commit subject `feat(foto-produk): …` ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Dev DB holds real data: tests never write to the dev uploads folder; made-up values only. Stop the dev server before the full suite.

## Review Focus

1. A save that fails validation (e.g. blank name) after a photo was picked: no file is left on disk and the old photo stays (test in Task 2).
2. A typed link pointing at another organization's photo (`/uploads/products/<other>/….jpg`) or a `javascript:` link: refused, and nothing is deleted (test in Task 2).
3. A file named `.jpg` whose bytes are SVG/HTML: refused at save, nothing stored (test in Task 2).
4. A request for `/uploads/../config/...`, an `.svg`/`.html` placed in the folder, or the folder itself: 404, never served (test in Task 3).
5. Replacing a photo twice in a row: only the latest file remains for that product (test in Task 2).

---

### Task 1: Storage module and its folder

**Files:**
- Create: `lib/zahlungs/catalog/photos.ex`
- Modify: `config/config.exs` (dev default), `config/test.exs`, `config/runtime.exs` (`UPLOADS_DIR`), `.gitignore`, `.dockerignore`
- Test: `test/zahlungs/catalog/photos_test.exs`

**Interfaces:**
- Produces:
  - `Photos.uploads_dir() :: String.t()` (absolute, from config)
  - `Photos.detect_type(binary) :: {:ok, "jpg" | "png" | "webp"} | :error`
  - `Photos.store(organization_id :: integer, binary) :: {:ok, address :: String.t()} | {:error, :invalid_image | :too_large}`
  - `Photos.delete(address :: String.t() | nil, organization_id :: integer) :: :ok` (ignores nil, links, other orgs, bad names; logs a failed `File.rm`)
  - `Photos.own?(address, organization_id) :: boolean` (address matches `~r{^/uploads/products/<org>/[0-9a-f]{32}\.(jpg|png|webp)$}`)
  - `Photos.path(address) :: String.t()` (file path for an own address)
  - `Photos.max_bytes() :: 1_000_000`

- [ ] **Step 1: Write the failing tests** (`async: true`, made-up bytes: `@jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "x"`, `@png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>> <> "x"`, `@webp "RIFF" <> <<0, 0, 0, 0>> <> "WEBPx"`)

```elixir
test "detects JPEG, PNG and WebP by their bytes only" do
  assert Photos.detect_type(@jpeg) == {:ok, "jpg"}
  assert Photos.detect_type(@png) == {:ok, "png"}
  assert Photos.detect_type(@webp) == {:ok, "webp"}
  assert Photos.detect_type("<svg xmlns=\"http://www.w3.org/2000/svg\"/>") == :error
  assert Photos.detect_type("<html><script>") == :error
  assert Photos.detect_type("") == :error
end

test "stores under the organization's folder with a random name" do
  {:ok, address} = Photos.store(42, @png)
  assert address =~ ~r{^/uploads/products/42/[0-9a-f]{32}\.png$}
  assert File.read!(Photos.path(address)) == @png
  {:ok, other} = Photos.store(42, @png)
  refute other == address
end

test "refuses what isn't an image, and what is too big" do
  assert Photos.store(42, "<svg/>") == {:error, :invalid_image}
  assert Photos.store(42, @jpeg <> :binary.copy("a", 1_000_000)) == {:error, :too_large}
end

test "deletes only its own organization's files" do
  {:ok, mine} = Photos.store(42, @jpeg)
  {:ok, theirs} = Photos.store(7, @jpeg)
  assert Photos.delete(theirs, 42) == :ok and File.exists?(Photos.path(theirs))
  for bad <- [nil, "https://contoh.id/a.jpg", "/uploads/products/42/../../x.jpg", "/uploads/products/42/a.svg"],
      do: assert Photos.delete(bad, 42) == :ok
  assert Photos.delete(mine, 42) == :ok
  refute File.exists?(Photos.path(mine))
end
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs/catalog/photos_test.exs` — Expected: FAIL (module undefined).

- [ ] **Step 3: Implement** — names from `:crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)`; `File.mkdir_p!` the org folder; write the file only after both checks. Config: `config.exs` `config :zahlungs, :uploads_dir, Path.expand("../uploads", __DIR__)`; `test.exs` `Path.join(System.tmp_dir!(), "zahlungs_test_uploads")`; `runtime.exs` (prod block) `if dir = System.get_env("UPLOADS_DIR"), do: config :zahlungs, :uploads_dir, dir`. Add `/uploads/` to `.gitignore` and `uploads/` to `.dockerignore`.

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(foto-produk): photo storage on the server's disk`

---

### Task 2: Catalog decides `image_url`

**Files:**
- Modify: `lib/zahlungs/catalog.ex` (`create_product/3`, `update_product/4`), `lib/zahlungs/catalog/product.ex` (link check), `test/zahlungs_web/live/cashier_live_test.exs:341` (fixture link → `https://contoh.id/es-kopi.png`)
- Test: `test/zahlungs/catalog_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `Catalog.create_product(scope, attrs, opts \\ [])`, `Catalog.update_product(scope, product, attrs, opts \\ [])` with `opts[:photo] :: {:upload, binary} | :remove | nil`. Errors come back as `{:error, changeset}` with the message on `:image_url`.

- [ ] **Step 1: Write the failing tests** (a `describe "photos"`; `@jpeg`/`@png` as in Task 1; `Photos.path/1` to check files)

```elixir
test "an uploaded photo becomes the product's image" # create with {:upload, @jpeg}: image_url =~ "/uploads/products/#{org}/", file exists
test "replacing it twice leaves only the latest file" # first, second, third upload: only third's file exists
test "Hapus foto empties the image and removes the file" # :remove → image_url nil, file gone
test "a typed link replaces an uploaded photo and removes its file" # attrs %{"image_url" => "https://contoh.id/a.jpg"}
test "a typed link must be http or https" do
  # "javascript:alert(1)", "/images/x.png", "/uploads/products/#{other_org}/#{32 hex}.jpg"
  # → {:error, cs}, errors_on(cs).image_url == ["Link gambar harus diawali http:// atau https://"]
  # and an existing upload's file still exists
end
test "bytes that aren't an image are refused and nothing is stored" # {:upload, "<svg/>"} → error "Foto harus JPG, PNG atau WebP.", no new file in the org folder
test "a too big file is refused" # → "Foto terlalu besar (maks. 1 MB)."
test "a save that fails keeps the old photo and leaves no new file" # update with name "" + {:upload, @png}: error, old file exists, org folder holds only the old file
test "no photo option and no link keeps the image" # update %{name: "Baru"} → image_url unchanged
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs/catalog_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement**

`Product.changeset/2`: `validate_format(:image_url, ~r{^https?://}i, message: "Link gambar harus diawali http:// atau https://")` (blank → nil first). Catalog: build the changeset from attrs; then by `opts[:photo]`: `{:upload, bin}` → `Photos.store(org_id, bin)` (org = product's, or `Repo.get_org_id()` for a new one); on error add the copy above to `:image_url` and return `{:error, changeset}` without saving; on ok `put_change(:image_url, address)`. `:remove` → `put_change(:image_url, nil)`. Save as now (`save_with_stock`); on `{:error, _}` delete the new address; on `{:ok, product}` delete the old `image_url` when it differs from the new one.

- [ ] **Step 4: Run them, plus the cashier test** — `mix test test/zahlungs/catalog_test.exs test/zahlungs_web/live/cashier_live_test.exs` — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(foto-produk): the catalog stores, replaces and removes a product's photo`

---

### Task 3: Serving `/uploads`, deploy guide

**Files:**
- Modify: `lib/zahlungs_web/endpoint.ex`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/controllers/uploads_test.exs`

**Interfaces:**
- Consumes: `Photos.uploads_dir/0`, `Photos.store/2`.

- [ ] **Step 1: Write the failing tests** (`ConnCase`, no login)

```elixir
test "a stored photo is served with its type and nosniff" do
  {:ok, address} = Photos.store(42, @jpeg)
  conn = get(build_conn(), address)
  assert conn.status == 200
  assert get_resp_header(conn, "content-type") |> hd() =~ "image/jpeg"
  assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
end

test "nothing but photos is served from the folder" do
  dir = Path.join(Photos.uploads_dir(), "products/42")
  File.mkdir_p!(dir)
  File.write!(Path.join(dir, "evil.svg"), "<svg/>")
  File.write!(Path.join(dir, "evil.html"), "<script>")
  for path <- ["/uploads/products/42/evil.svg", "/uploads/products/42/evil.html",
               "/uploads/products/42/", "/uploads/../config/config.exs"] do
    assert get(build_conn(), path).status == 404
  end
end
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs_web/controllers/uploads_test.exs` — Expected: FAIL (404 for the photo).

- [ ] **Step 3: Implement** — a function plug placed right after the existing `Plug.Static`: for request paths matching `~r{^/uploads/products/\d+/[0-9a-f]{32}\.(jpg|jpeg|png|webp)$}` call `Plug.Static.call(conn, Plug.Static.init(at: "/uploads", from: Photos.uploads_dir(), headers: %{"x-content-type-options" => "nosniff"}))`; anything else under `/uploads` falls through to the router's 404. DEPLOYMENT.md: `-v /srv/zahlungs/uploads:/app/uploads -e UPLOADS_DIR=/app/uploads` in both `docker run` examples, a bare-metal folder outside the release, the backup checklist line covering the folder, and the warning that without a volume photos are lost when the container is replaced.

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(foto-produk): serve product photos from the uploads folder`

---

### Task 4: The form, the resize hook, docs

**Files:**
- Modify: `lib/zahlungs_web/live/product_live/form_component.ex`, `assets/js/app.js` (hook `PhotoResize`), `CLAUDE.md`
- Test: `test/zahlungs_web/live/product_live_test.exs`

**Interfaces:**
- Consumes: Task 2's `photo:` option.
- Produces: `FormComponent.photo_choice(uploads :: [binary], remove? :: boolean) :: {:upload, binary} | :remove | nil` (public, pure); upload name `:photo`; link field `product[image_link]`.

- [ ] **Step 1: Write the failing tests**

```elixir
test "photo_choice picks the upload, then Hapus foto, else nothing" do
  assert FormComponent.photo_choice(["bytes"], false) == {:upload, "bytes"}
  assert FormComponent.photo_choice(["bytes"], true) == {:upload, "bytes"}
  assert FormComponent.photo_choice([], true) == :remove
  assert FormComponent.photo_choice([], false) == nil
end

# render_component (see the existing "menu products" helpers):
# - "Foto", "Pilih foto", "JPG, PNG atau WebP. Dikecilkan otomatis.", "atau pakai link gambar"
# - a file input for upload "photo" (accept .jpg,.jpeg,.png,.webp) inside an element with phx-hook="PhotoResize"
# - no input named product[image_url]; an input named product[image_link]
# - a product with an uploaded photo: an <img> with its address, "Hapus foto", and an empty link field
# - a product with an https link: the link field holds it
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs_web/live/product_live_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement**

Component: `allow_upload(:photo, accept: ~w(.jpg .jpeg .png .webp), max_entries: 1, max_file_size: 1_000_000)` once (guard on `socket.assigns[:uploads]`); a `remove_photo` assign toggled by "Hapus foto"; upload errors shown with the Global Constraints copy. Save: `consume_uploaded_entries(socket, :photo, fn %{path: p}, _ -> {:ok, File.read!(p)} end)`, map `"image_link"` → `"image_url"` only when non-blank, pass `photo: photo_choice(bins, remove?)` to the Catalog call. Hook `PhotoResize`: on change of its visible picker, draw the image on a canvas (longest side ≤ 800, never enlarged), `toBlob("image/jpeg", 0.85)`, `this.upload("photo", [file])`; on any failure upload the original file. CLAUDE.md: the uploads folder, `Photos`, the `photo:` option, `/uploads`, `UPLOADS_DIR`.

- [ ] **Step 4: Run them, then everything** — `mix test test/zahlungs_web/live/product_live_test.exs`, then (dev server stopped) `mix compile --warnings-as-errors && mix format --check-formatted && mix credo && mix test` — Expected: PASS, 0 failures, credo no issues.

- [ ] **Step 5: Commit** — `feat(foto-produk): pick a product photo on the product form`
