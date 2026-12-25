.PHONY: export

export:
	rm -rf dist
	mkdir -p dist/en dist/assets
	cp src/index.html src/style.css src/release.js dist/
	cp src/en/index.html dist/en/
	cp -R src/assets/shots src/assets/social dist/assets/
	cp src/assets/apple-touch-icon.png dist/assets/
	cp ../App/Main/Assets.xcassets/AppIcon.appiconset/TokenDog-128.png dist/assets/tokendog.png
	cp ../App/Main/AppIcon-LICENSE.txt dist/assets/AppIcon-LICENSE.txt
	find dist -name .DS_Store -delete
