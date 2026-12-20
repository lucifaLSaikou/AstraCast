package duelweb

import (
	"compress/gzip"
	"embed"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
)

//go:embed all:assets
var embeddedFS embed.FS

// Handler serves the embedded AstroDX Duel Broadcast Stage, offline OCR bundle,
// 1,513-song official [DX]/[ST] visual-fingerprint catalog, and jacket cover thumbnails.
type Handler struct {
	coversDir string
}

// NewHandler creates a Duel web handler, auto-discovering the official cover thumbnail folder when coversDir is empty.
func NewHandler(coversDir string) *Handler {
	dir := strings.TrimSpace(coversDir)
	if dir == "" {
		dir = autoDiscoverCoversDir()
	}
	return &Handler{coversDir: dir}
}

func autoDiscoverCoversDir() string {
	candidates := []string{
		"duel-covers",
		filepath.Join("server", "duel-covers"),
		filepath.Join("..", "server", "duel-covers"),
		"/opt/astracast/duel-covers",
		"/opt/koa3rd/duel-covers",
	}
	if exe, err := os.Executable(); err == nil {
		exeDir := filepath.Dir(exe)
		candidates = append([]string{
			filepath.Join(exeDir, "duel-covers"),
			filepath.Join(exeDir, "..", "duel-covers"),
		}, candidates...)
	}
	for _, c := range candidates {
		if info, err := os.Stat(c); err == nil && info.IsDir() {
			return c
		}
	}
	return ""
}

// Register mounts all AstroDX Duel Broadcast routes onto an http.ServeMux.
func (h *Handler) Register(mux *http.ServeMux) {
	mux.HandleFunc("/duel", h.handleIndex)
	mux.HandleFunc("/duel/", h.handleDuelSubpath)
	mux.HandleFunc("/api/duel/catalog", h.handleCatalog)
	mux.HandleFunc("/api/duel/cover/", h.handleCover)
}

func (h *Handler) handleIndex(w http.ResponseWriter, r *http.Request) {
	data, err := embeddedFS.ReadFile("assets/index.html")
	if err != nil {
		http.Error(w, "Duel stage assets not embedded", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	_, _ = w.Write(data)
}

func (h *Handler) handleDuelSubpath(w http.ResponseWriter, r *http.Request) {
	rel := strings.TrimPrefix(r.URL.Path, "/duel/")
	if rel == "" || rel == "index.html" {
		h.handleIndex(w, r)
		return
	}

	// Serve offline Tesseract WASM & JS bundle (/duel/tesseract/...)
	if strings.HasPrefix(rel, "tesseract/") {
		name := filepath.Base(strings.TrimPrefix(rel, "tesseract/"))
		h.serveTesseractFile(w, r, name)
		return
	}

	// Serve embedded stage CSS/JS (/duel/assets/...)
	if strings.HasPrefix(rel, "assets/") {
		name := filepath.Base(strings.TrimPrefix(rel, "assets/"))
		data, err := embeddedFS.ReadFile("assets/" + name)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		switch {
		case strings.HasSuffix(name, ".css"):
			w.Header().Set("Content-Type", "text/css; charset=utf-8")
		case strings.HasSuffix(name, ".js"):
			w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
		case strings.HasSuffix(name, ".json"):
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
		default:
			w.Header().Set("Content-Type", "application/octet-stream")
		}
		w.Header().Set("Cache-Control", "no-cache")
		_, _ = w.Write(data)
		return
	}

	http.NotFound(w, r)
}

func (h *Handler) serveTesseractFile(w http.ResponseWriter, r *http.Request, name string) {
	// eng.traineddata.gz is expected to remain gzip-compressed when fetched by Tesseract.js!
	if name == "eng.traineddata.gz" {
		data, err := embeddedFS.ReadFile("assets/tesseract/eng.traineddata.gz")
		if err != nil {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Cache-Control", "public, max-age=604800")
		_, _ = w.Write(data)
		return
	}

	// For .js and .wasm files stored pre-compressed as .gz in embed FS:
	gzPath := "assets/tesseract/" + name + ".gz"
	gzData, err := embeddedFS.ReadFile(gzPath)
	if err != nil {
		// Fallback to uncompressed if present
		raw, err2 := embeddedFS.ReadFile("assets/tesseract/" + name)
		if err2 != nil {
			http.NotFound(w, r)
			return
		}
		setAssetContentType(w, name)
		w.Header().Set("Cache-Control", "public, max-age=604800")
		_, _ = w.Write(raw)
		return
	}

	setAssetContentType(w, name)
	w.Header().Set("Cache-Control", "public, max-age=604800")
	if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
		w.Header().Set("Content-Encoding", "gzip")
		_, _ = w.Write(gzData)
		return
	}

	// Decompress on the fly for clients not advertising Accept-Encoding: gzip
	gr, err := gzip.NewReader(strings.NewReader(string(gzData)))
	if err != nil {
		http.Error(w, "corrupt embedded asset", http.StatusInternalServerError)
		return
	}
	defer gr.Close()
	_, _ = io.Copy(w, gr)
}

func setAssetContentType(w http.ResponseWriter, name string) {
	switch {
	case strings.HasSuffix(name, ".wasm"):
		w.Header().Set("Content-Type", "application/wasm")
	case strings.HasSuffix(name, ".js"):
		w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
	default:
		w.Header().Set("Content-Type", "application/octet-stream")
	}
}

func (h *Handler) handleCatalog(w http.ResponseWriter, r *http.Request) {
	gzData, err := embeddedFS.ReadFile("assets/catalog.json.gz")
	if err != nil {
		http.Error(w, `{"count":0,"songs":[]}`, http.StatusOK)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "public, max-age=86400")
	if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
		w.Header().Set("Content-Encoding", "gzip")
		_, _ = w.Write(gzData)
		return
	}
	f, err := embeddedFS.Open("assets/catalog.json.gz")
	if err != nil {
		http.Error(w, "catalog read error", http.StatusInternalServerError)
		return
	}
	defer f.Close()
	gr, err := gzip.NewReader(f)
	if err != nil {
		http.Error(w, "catalog gunzip error", http.StatusInternalServerError)
		return
	}
	defer gr.Close()
	_, _ = io.Copy(w, gr)
}

func (h *Handler) handleCover(w http.ResponseWriter, r *http.Request) {
	if h.coversDir == "" {
		http.NotFound(w, r)
		return
	}
	name := filepath.Base(strings.TrimPrefix(r.URL.Path, "/api/duel/cover/"))
	if name == "" || name == "." || strings.Contains(name, "..") {
		http.NotFound(w, r)
		return
	}
	if !strings.HasSuffix(strings.ToLower(name), ".jpg") && !strings.HasSuffix(strings.ToLower(name), ".png") {
		name += ".jpg"
	}
	full := filepath.Join(h.coversDir, name)
	if _, err := os.Stat(full); err != nil {
		if errorsIsNotExist(err) {
			http.NotFound(w, r)
			return
		}
	}
	w.Header().Set("Cache-Control", "public, max-age=604800")
	http.ServeFile(w, r, full)
}

func errorsIsNotExist(err error) bool {
	return os.IsNotExist(err) || err == fs.ErrNotExist
}
