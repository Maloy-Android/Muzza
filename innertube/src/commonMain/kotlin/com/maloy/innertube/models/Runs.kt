package com.maloy.innertube.models

import kotlinx.serialization.Serializable

@Serializable
data class Runs(
    val runs: List<Run>?,
)

@Serializable
data class Run(
    val text: String,
    val navigationEndpoint: NavigationEndpoint?,
)

fun List<Run>.splitBySeparator(): List<List<Run>> {
    val res = mutableListOf<List<Run>>()
    var tmp = mutableListOf<Run>()
    forEach { run ->
        if (run.text == " • ") {
            res.add(tmp)
            tmp = mutableListOf()
        } else {
            tmp.add(run)
        }
    }
    res.add(tmp)
    return res
}

fun List<List<Run>>.clean(): List<List<Run>> =
    if (getOrNull(0)?.getOrNull(0)?.navigationEndpoint != null) this
    else this.drop(1)

fun List<Run>.oddElements() = filterIndexed { index, _ ->
    index % 2 == 0
}

// Album subtitles look like "Album • Artist, Artist • 2020"; artists live in the second segment.
fun List<Run>?.albumArtists(): List<Artist> {
    val runs = this ?: return emptyList()
    val linked = runs.filter {
        val id = it.navigationEndpoint?.browseEndpoint?.browseId
        id != null && !id.startsWith("MPRE") && !id.startsWith("OLAK")
    }
    val picked = linked.ifEmpty {
        runs.splitBySeparator().getOrNull(1).orEmpty().oddElements()
            .filter { it.text.isNotBlank() && !it.text.matches(Regex("\\d{4}")) }
    }
    return picked.map { Artist(name = it.text, id = it.navigationEndpoint?.browseEndpoint?.browseId) }
}
