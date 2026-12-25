const releaseApi = 'https://api.github.com/repos/xinyang20/TokenDog/releases/latest'
const cacheKey = 'tokendog-latest-release'
const english = document.documentElement.lang.startsWith('en')

async function latestRelease() {
  const cached = sessionStorage.getItem(cacheKey)
  if (cached) return JSON.parse(cached)
  const response = await fetch(releaseApi, { headers: { Accept: 'application/vnd.github+json' } })
  if (!response.ok) return null
  const { tag_name, html_url, published_at } = await response.json()
  const release = { tag: tag_name, url: html_url, date: published_at }
  sessionStorage.setItem(cacheKey, JSON.stringify(release))
  return release
}

// 读取失败时保持隐藏，下载按钮不受影响。
latestRelease()
  .then((release) => {
    if (!release?.tag) return
    document.querySelector('[data-release-version]').textContent = release.tag
    document.querySelector('[data-release-link]').href = release.url
    if (release.date) {
      const date = new Intl.DateTimeFormat(english ? 'en-US' : 'zh-CN', { year: 'numeric', month: 'long', day: 'numeric' }).format(new Date(release.date))
      document.querySelector('[data-release-date]').textContent = english ? ', released ' + date : '，' + date + '发布'
    }
    document.querySelector('[data-release]').hidden = false
  })
  .catch(() => {})
