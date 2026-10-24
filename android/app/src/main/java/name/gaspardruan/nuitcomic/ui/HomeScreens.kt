package name.gaspardruan.nuitcomic.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.flow.distinctUntilChanged
import name.gaspardruan.nuitcomic.R
import name.gaspardruan.nuitcomic.data.Comic
import name.gaspardruan.nuitcomic.data.HomeSection
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

@Composable
internal fun HomeScreen(model: AppViewModel, onComic: (Comic) -> Unit, modifier: Modifier) {
    val home by model.home.collectAsStateWithLifecycle()
    val random by model.random.collectAsStateWithLifecycle()
    val columns = (LocalConfiguration.current.screenWidthDp / 150).coerceIn(3, 6)
    val feed = home.value
    if (feed == null) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            if (home.loading) LoadingState() else ErrorState(home.error, model::reloadHome)
        }
        return
    }
    LazyColumn(modifier.fillMaxSize()) {
        if (home.loading) item { LoadingState(Modifier.height(64.dp)) }
        if (home.error != null) item { ErrorState(home.error, model::reloadHome) }
        val sections = feed.sections.keys
        sections.forEach { section ->
            val comics = feed.sections[section].orEmpty()
            if (comics.isNotEmpty()) {
                item(key = "heading-$section") {
                    Row(
                        Modifier.fillMaxWidth().clickable { model.navigate(Destination.Section(section)) }
                            .padding(start = 16.dp, end = 12.dp, top = 24.dp, bottom = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(stringResource(section.titleResource), style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                        Icon(Icons.Default.ChevronRight, stringResource(R.string.common_see_all), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                comicGrid(comics, section.name, columns, onComic)
            }
        }
        item(key = "random-heading") {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.section_random), Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                IconButton(onClick = model::refreshRandom, enabled = !random.loading) { Icon(Icons.Default.Refresh, stringResource(R.string.common_refresh)) }
            }
        }
        if (random.loading && random.value == null) item { LoadingState(Modifier.height(110.dp)) }
        if (random.error != null) item { ErrorState(random.error, model::refreshRandom) }
        comicGrid(random.value.orEmpty(), "random", columns, onComic)
        item { Box(Modifier.height(24.dp)) }
    }
}

@Composable
internal fun SectionScreen(model: AppViewModel, onComic: (Comic) -> Unit, modifier: Modifier) {
    val state by model.section.collectAsStateWithLifecycle()
    val scroll = rememberLazyListState()
    var scrolledSection by rememberSaveable { mutableStateOf(state.section?.name) }
    var scrolledDay by rememberSaveable { mutableIntStateOf(state.day) }
    LaunchedEffect(state.section, state.day) {
        if (scrolledSection != state.section?.name || scrolledDay != state.day) {
            scrolledSection = state.section?.name
            scrolledDay = state.day
            scroll.scrollToItem(0)
        }
    }
    LaunchedEffect(scroll, state.comics.size, state.loading, state.finished, state.error) {
        snapshotFlow { (scroll.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: -1) >= state.comics.size - 4 }
            .distinctUntilChanged()
            .collect { nearEnd ->
                if (nearEnd && !state.loading && !state.finished && state.error == null) model.nextPage()
            }
    }
    Column(modifier.fillMaxSize()) {
        if (state.section in setOf(HomeSection.POPULAR, HomeSection.NEW, HomeSection.RECOMMENDED)) {
            val today = LocalDate.now(ZoneId.of("Asia/Shanghai"))
            Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                (0..6).forEach { day ->
                    FilterChip(selected = state.day == day, onClick = { model.selectSectionDay(day) }, label = {
                        Text(when (day) {
                            0 -> stringResource(R.string.section_today)
                            1 -> stringResource(R.string.section_yesterday)
                            else -> today.minusDays(day.toLong()).format(DateTimeFormatter.ofLocalizedDate(FormatStyle.SHORT))
                        })
                    })
                }
            }
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = scroll, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            items(state.comics, key = { it.id }) { comic -> ComicRow(comic, { onComic(comic) }) }
            item {
                when {
                    state.loading -> LoadingState(Modifier.height(110.dp))
                    state.error != null -> ErrorState(state.error, model::nextPage)
                    state.finished -> Text(
                        stringResource(if (state.comics.isEmpty()) R.string.common_empty else R.string.common_end),
                        Modifier.fillMaxWidth().padding(24.dp),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}
