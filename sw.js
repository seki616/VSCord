"use strict";

const CACHE_NAME = "kurashi-kakeibo-v8";
const APP_SHELL = [
  "./",
  "./index.html",
  "./kakeibo.html",
  "./timer.html",
  "./credentials.html",
  "./shopping.html",
  "./manifest.webmanifest",
  "./credentials.webmanifest",
  "./credentials-icon-lock-180.png",
  "./credentials-icon-lock-192.png",
  "./credentials-icon-lock-512.png",
  "./credentials-icon-book-180.png",
  "./credentials-icon-book-192.png",
  "./credentials-icon-book-512.png",
  "./credentials-icon-key-180.png",
  "./credentials-icon-key-192.png",
  "./credentials-icon-key-512.png",
  "./icon.svg",
  "./icon-180.png",
  "./icon-192.png",
  "./icon-512.png"
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(APP_SHELL))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys
        .filter((key) => key.startsWith("kurashi-kakeibo-") && key !== CACHE_NAME)
        .map((key) => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET" || new URL(request.url).origin !== self.location.origin) return;

  if (request.mode === "navigate") {
    event.respondWith(
      fetch(request).then((response) => {
        if (!response.ok) return response;
        return caches.open(CACHE_NAME)
          .then((cache) => cache.put(request, response.clone()))
          .then(() => response);
      }).catch(() => caches.match(request, { ignoreSearch: true })
        .then((cached) => cached || caches.match("./index.html")))
    );
    return;
  }

  event.respondWith(
    caches.match(request).then((cached) => {
      if (cached) return cached;
      return fetch(request);
    })
  );
});
