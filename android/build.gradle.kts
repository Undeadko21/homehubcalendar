plugins {
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
    id("app.cash.paparazzi") version "1.3.5" apply false
}

project(":app") {
    pluginManager.withPlugin("com.android.application") {
        // Единственный интерфейс для Android — та же сборка Vue. Отдельный каталог
        // не пересекается с dist сайта или старым Service Worker в WebView.
        val frontendDir = rootProject.file("../frontend")
        val calendarAssets = layout.buildDirectory.dir("generated/calendarAssets")
        val webDependencies by tasks.registering(Exec::class) {
            workingDir(frontendDir)
            inputs.files(frontendDir.resolve("package.json"), frontendDir.resolve("package-lock.json"))
            commandLine("npm", "ci", "--no-audit", "--no-fund")
            onlyIf { !frontendDir.resolve("node_modules/.bin/vite").exists() }
        }
        val calendarShell by tasks.registering(Exec::class) {
            dependsOn(webDependencies)
            workingDir(frontendDir)
            inputs.files(fileTree(frontendDir) {
                include("src/**", "public/**", "index.html", "package*.json", "vite.config.js")
            })
            outputs.dir(calendarAssets)
            environment("VITE_BUILD", "")
            commandLine("npm", "run", "build", "--", "--base=/__hh_android/",
                "--outDir", calendarAssets.get().dir("calendar").asFile.absolutePath, "--emptyOutDir")
        }
        extensions.getByType<com.android.build.api.dsl.ApplicationExtension>().sourceSets["main"].assets.srcDir(calendarAssets)
        tasks.matching { it.name == "preBuild" }.configureEach { dependsOn(calendarShell) }
    }
}
