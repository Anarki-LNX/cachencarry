import type { APIRoute } from 'astro';
import { SITE } from '~/config/site';

// Many tools look for /sitemap.xml first. The real list comes from @astrojs/sitemap
// (sitemap-index.xml and sitemap-0.xml), this file only points to it.
export const GET: APIRoute = () =>
  new Response(
    `<?xml version="1.0" encoding="UTF-8"?>
<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><sitemap><loc>${new URL('/sitemap-0.xml', SITE.url).href}</loc></sitemap></sitemapindex>
`,
    { headers: { 'Content-Type': 'application/xml; charset=utf-8' } },
  );
